"""RSR-v4P bit-exact, clock-accurate reference model.

Key architectural differences vs RSR v3.2:
  1. Whole-stage inter-stage bypass MUX (private 4:1/3:1/2:1 per stage) replaces
     internal pass-through MUX g_omux2; bypass[j] = mask[j] | (roving & (p == j)).
  2. Synchronous parallel comparison: when roving at position p with next active
     checker c = above(~mask, p), both p and c read the SAME upstream register
     R[u] on cycle t, execute the SAME micro-rotation i = p - rb[p], and write
     R[p+1] and R[c+1]. On cycle t+1, global comparator compares R[p+1] vs R[c+1]
     using 10-bit signature sq = sig(x, y, z, neg) plus explicit valid bit check
     (vp | vc) & ((vp != vc) | (sq[p] != sq[c])).
  3. Doorstep signature placement: sq[j] (j=0..11) is computed at stage j+1's
     input port in0 (covering the R[j+1] -> st[j+1] trunk); sq[12] is computed
     at the output boundary.
  4. R_MAX = 2, NOPT = 4 (full roving & tentative-removal rollback preserved for
     2nd fault); no L2 stage-12 y-only trim; alarm drains pipeline before
     dropping roving; post-mask/post-pmove pfix holds input so rb chain settles
     and c_r registers cleanly.

Evidence layer: Python bit-exact model.
"""
import sys
from pathlib import Path

CORDIC_MODEL_DIR = Path("/home/xdu/l/cordic_seu/model")
sys.path.insert(0, str(CORDIC_MODEL_DIR))
from cordic.spec import Params, constants  # noqa: E402
from cordic.bitexact import fold, wrap     # noqa: E402

P = Params(iterations=13, xy_width=19, z_guard=6, out_width=12, amp_minus1=True)
X0, ATAN, _ = constants(P)
NST = 13
XY_W, Z_W, SIG_W = 19, 18, 10
ALL = (1 << NST) - 1
NONE4 = 15


def rot(x, y, z, i):
    if z >= 0:
        return wrap(x - (y >> i), XY_W), wrap(y + (x >> i), XY_W), wrap(z - ATAN[i], Z_W)
    return wrap(x + (y >> i), XY_W), wrap(y - (x >> i), XY_W), wrap(z + ATAN[i], Z_W)


def out_word(y, neg):
    r = max(-2047, min(2047, (y + 32) >> 6))
    return -r if neg else r


def ref(m):
    out = []
    for c in range(4096):
        _, z, neg = fold(P, c)
        x, y = X0, 0
        for s in range(m):
            x, y, z = rot(x, y, z, s)
        out.append(out_word(y, neg))
    return out


REF = {m: ref(m) for m in range(8, 14)}


def sig57(x, y, z, neg):
    """10-bit mod-10 XOR signature of canonical 57-bit word {neg, z[17:0], y[18:0], x[18:0]}."""
    w = ((neg & 1) << 56) | ((z & ((1 << Z_W) - 1)) << 38) | ((y & ((1 << XY_W) - 1)) << 19) | (x & ((1 << XY_W) - 1))
    s = 0
    for k in range(57):
        if (w >> k) & 1:
            s ^= (1 << (k % SIG_W))
    return s


def popc(v):
    return bin(v).count("1")


def force_signed(v, w, bit, val):
    u = v & ((1 << w) - 1)
    u = (u | (1 << bit)) if val else (u & ~(1 << bit))
    return u - (1 << w) if (u >> (w - 1)) & 1 else u


def apply_word_fault(f, word):
    """Apply fault tuple (..., field, bit, val) to dict word {x, y, z, neg, v}."""
    field, bit, val = f[-3], f[-2], f[-1]
    w = dict(word)
    if field == "x":
        w["x"] = force_signed(w["x"], XY_W, bit, val)
    elif field == "y":
        w["y"] = force_signed(w["y"], XY_W, bit, val)
    elif field == "z":
        w["z"] = force_signed(w["z"], Z_W, bit, val)
    elif field == "neg":
        w["neg"] = 1 if val else 0
    elif field == "v":
        w["v"] = 1 if val else 0
    return w


class Rsr4P:
    """Clock-accurate, bit-exact RSR-v4P model matching cordic_sin_rsr_v4p.sv."""

    def __init__(self, R_MAX=2, stop_at_rmax=False, dwell=256, flush=16, drain=16,
                 sweeps=1, ndec=2, faults=()):
        self.R_MAX = R_MAX
        self.stop_at_rmax = bool(stop_at_rmax)
        self.NOPT = (R_MAX + 1) if self.stop_at_rmax else (R_MAX + 2)
        self.PFIX_MASK = self.NOPT - 1   # post-mask hold clocks so rb chain settles before sample arrives
        self.dwell = dwell
        self.flush = flush
        self.drain_n = drain
        self.sweeps = sweeps
        self.ndec = ndec
        self.faults = list(faults)

        # Registers R[0..13]: always hold dict(x, y, z, neg, v, code) (even when v=0, data persists!)
        self.R = [dict(x=0, y=0, z=0, neg=0, v=0, code=None) for _ in range(NST + 1)]
        self.R[0]["x"] = X0
        self.rb = [0] * NST
        self.out_v = 0
        self.out_sin = 0
        self.out_code = None

        # Global registered comparator output
        self.mis_r = 0

        # Controller state
        self.mask = 0
        self.p = 0
        self.c = 1
        self.dir = 1
        self.rov = True
        self.held = 0
        self.coll = False
        self.cand = 0
        self.pa = 0
        self.pb = 0
        self.multi = False
        self.rv = False
        self.rc = 0
        self.nsw = 0
        self.s_lo = False
        self.s_hi = False
        self.m_lo = False
        self.m_hi = False
        self.armed = False
        self.last_rm = 0
        self.tv = False
        self.tt = 0
        self.tb = 0
        self.sus = 0
        self.rsv = False
        self.rs = 0
        self.ndec_c = 0
        self.drain_c = 0
        self.pmove = False
        self.apend = False
        self.apend_why = 0
        self.pfix_c = 0
        self.alarm = False
        self.alarm_why = 0  # 0=none, 1=span, 2=last-ambiguous/budget, 3=ndec

        self.events = []
        self.clk = 0
        self.n_launch = 0
        self.n_hold = 0
        self.n_mis = 0

    # ---- helper functions matching RTL ----
    @staticmethod
    def _above(al, q):
        for j in range(q + 1, NST):
            if (al >> j) & 1:
                return j
        return NONE4

    @staticmethod
    def _below(al, q):
        for j in range(q - 1, -1, -1):
            if (al >> j) & 1:
                return j
        return NONE4

    @staticmethod
    def _top(v):
        for j in range(NST - 1, -1, -1):
            if (v >> j) & 1:
                return j
        return NONE4

    @staticmethod
    def _enc1(v):
        r = 0
        for j in range(NST):
            if (v >> j) & 1:
                r |= j
        return r

    def positions(self, m=None):
        mm = self.mask if m is None else m
        al = (~mm) & ALL
        t = self._top(al)
        if t == NONE4:
            return 0
        return al & ~(1 << t)

    def ready(self):
        return (self.drain_c == 0) and (self.pfix_c == 0)

    def force_mask(self, mask):
        """Force mask with empty pipeline."""
        self.mask = mask & ALL
        max_rov = (self.R_MAX - 1) if self.stop_at_rmax else self.R_MAX
        self.rov = (popc(self.mask) <= max_rov) and (self.positions(self.mask) != 0)
        self.held = 0
        self.coll = False
        self.rv = False
        self.drain_c = 0
        self.pmove = False
        self.apend = False
        self.apend_why = 0
        self.armed = False
        self.tv = False
        self.rsv = False
        self.ndec_c = 0
        self.alarm = False
        self.alarm_why = 0
        self.mis_r = 0
        self.pfix_c = self.PFIX_MASK
        # Ensure p is valid on next pfix clock (same as RTL)

    def _faults(self, kind, j):
        return [f for f in self.faults if f[0] == kind and f[1] == j]

    def _apply_sig_fault(self, j, sv):
        for f in self.faults:
            if f[0] == "sq" and f[1] == j:
                bit, val = f[2], f[3]
                sv = (sv | (1 << bit)) if val else (sv & ~(1 << bit))
        return sv

    def step(self, in_valid, code=0, en=True):
        """Execute one enabled clock (ce=1)."""
        R = self.R
        rdy = self.ready() if en else True
        launch = bool(in_valid) and rdy
        if bool(in_valid) and not rdy:
            self.n_hold += 1

        rov_eff = en and self.rov
        gp = self.p if rov_eff else NONE4
        gc = self.c if rov_eff else NONE4

        # bypass vector: mask[j] | (roving_eff && p == j)
        byp = self.mask | ((1 << gp) if gp != NONE4 else 0)

        # ---- 1. Doorstep reception of R[1..12] at st[1..12]'s in0 + output reception of R[13] ----
        # Trunk fault ("trunk", j, field, bit, val) corrupts R[j+1] on wire leaving st[j]
        # BEFORE reaching st[j+1]'s in0 (and thus hits doorstep sq[j] AND all downstream readers!).
        # Branch fault ("inmux", j, sel_branch, field, bit, val) corrupts stage j's private MUX branch sel_branch!
        R_wire = [dict(R[b]) for b in range(NST + 1)]
        for j in range(NST):
            for f in self._faults("trunk", j):
                R_wire[j + 1] = apply_word_fault(f, R_wire[j + 1])

        # Doorstep sq[j] for j = 0..12:
        #   sq[j] for j=0..11 computed at st[j+1]'s in0 from R_wire[j+1]
        #   sq[12] computed at output boundary from R_wire[13]
        sq = [0] * NST
        rv_door = [0] * NST
        for j in range(NST):
            rw = R_wire[j + 1]
            sq[j] = self._apply_sig_fault(j, sig57(rw["x"], rw["y"], rw["z"], rw["neg"]))
            rv_door[j] = rw["v"]

        # ---- 2. Global comparator (registered into mis_r for NEXT clock) ----
        # Gate off during pfix_c != 0 (c_r is still updating and R[p+1]/R[c+1] hold pre-move stale data)
        if rov_eff and (self.pfix_c == 0) and (gp < NST) and (gc < NST):
            vp = rv_door[gp]
            vc = rv_door[gc]
            mis_comb = 1 if ((vp | vc) and ((vp != vc) or (sq[gp] != sq[gc]))) else 0
        else:
            mis_comb = 0
        if mis_comb:
            self.n_mis += 1

        # ---- 3. Stages 0 .. 12 datapath (compute newR[1..13]) ----
        newR = [dict(R[b]) for b in range(NST + 1)]
        max_skip = self.NOPT - 1   # 3 for NOPT=4, 2 for NOPT=3
        for j in range(NST):
            # Private input bypass MUX
            sel = 0
            for s in range(1, min(max_skip, j) + 1):
                if (byp >> (j - s)) & 1:
                    sel = s
                else:
                    break
            # Source register index is j - sel
            src_idx = j - sel
            # Copy source word; apply private input-MUX branch fault if any
            a = dict(R_wire[src_idx])
            for f in self.faults:
                if f[0] == "inmux" and f[1] == j and f[2] == sel:
                    a = apply_word_fault(f, a)
            for f in self._faults("inmux_out", j):
                a = apply_word_fault(f, a)

            ob = 1 if (gp != NONE4 and gp < j) else 0
            ksel = self.rb[j] + ob
            if ksel >= self.NOPT:
                ksel = 0
            rot_idx = j - ksel if (j - ksel) >= 0 else 0
            dx, dy, dz = rot(a["x"], a["y"], a["z"], rot_idx)
            d = dict(x=dx, y=dy, z=dz, neg=a["neg"], v=a["v"], code=a["code"])

            for f in self._faults("add", j):
                d = apply_word_fault(f, d)
            for f in self.faults:
                if f[0] == "opt" and f[1] == j and f[2] == ksel:
                    d = apply_word_fault(f, d)
            for f in self._faults("reg", j):
                d = apply_word_fault(f, d)
            newR[j + 1] = d

        # ---- 4. Output stage (reads highest non-bypassed register among R[13..13-max_skip]) ----
        out_prev = (self.out_v, self.out_sin, self.out_code)
        out_sel = 0
        for s in range(1, max_skip + 1):
            if (byp >> (NST - s)) & 1:
                out_sel = s
            else:
                break
        osrc = R_wire[NST - out_sel]
        self.out_v = osrc["v"]
        self.out_sin = out_word(osrc["y"], osrc["neg"])
        self.out_code = osrc["code"]

        # ---- 5. R[0] fold stage ----
        if launch:
            _, z0, neg0 = fold(P, code)
            newR[0] = dict(x=X0, y=0, z=z0, neg=neg0, v=1, code=code)
            self.n_launch += 1
        else:
            newR[0] = dict(R[0])
            newR[0]["v"] = 0
            newR[0]["code"] = None

        # ---- 6. rb chain (free-running clock, 1 stage per clock, capped at NOPT-1) ----
        # Uses CURRENT self.mask (registered on clock edge, just like RTL!)
        rb_next = [0] * NST
        for j in range(1, NST):
            rb_next[j] = min(self.rb[j - 1] + ((self.mask >> (j - 1)) & 1), self.NOPT - 1)

        # ---- 7. Controller step (uses registered self.mis_r from previous clock) ----
        if en:
            self._ctrl_step(launch, self.mis_r)

        # ---- 8. Commit registers ----
        self.R = newR
        self.rb = rb_next
        self.mis_r = mis_comb
        self.clk += 1
        return launch, out_prev

    def _ctrl_step(self, launch, mis_in):
        al = self.positions(self.mask)
        s_up = self._above(al, self.p)
        s_dn = self._below(al, self.p)
        max_rov = (self.R_MAX - 1) if self.stop_at_rmax else self.R_MAX
        at_hi = (s_up == NONE4)
        at_lo = (s_dn == NONE4)

        # 1) Draining pipeline (before pmove, mask update, or alarm stop)
        if self.drain_c != 0:
            # During a pmove drain, (p, c) has NOT moved yet: still collect mismatches from in-flight samples!
            if self.pmove and self.rov and mis_in:
                pair_bits = (1 << self.p) | (1 << self.c)
                if not self.coll:
                    self.coll = True
                    self.cand = pair_bits
                    self.pa = self.p
                    self.pb = self.c
                    self.multi = False
                    self.s_lo = False
                    self.s_hi = False
                    self.rv = False
                    self.nsw = 0
                    self.events.append((self.clk, "collect", self.p, self.c))
                else:
                    self.cand &= pair_bits
                    if self.p != self.pa:
                        self.multi = True
            self.drain_c -= 1
            if self.drain_c == 0:
                if self.apend:
                    self.alarm = True
                    self.alarm_why = self.apend_why
                    self.rov = False
                    self.apend = False
                    self.events.append((self.clk, "alarm", self.alarm_why, self.last_rm, self.pa, self.pb))
                elif self.pmove:
                    # Endpoint (p, c) has now completely finished draining all in-flight samples!
                    if self.coll:
                        self.s_lo = self.s_lo or at_lo
                        self.s_hi = self.s_hi or at_hi
                    elif self.armed:
                        self.m_lo = self.m_lo or at_lo
                        self.m_hi = self.m_hi or at_hi
                        if self.m_lo and self.m_hi:
                            self.armed = False
                            self.tv = False
                    self.p = s_up if self.dir else s_dn
                    self.held = 0
                    self.pmove = False
                    self.pfix_c = 1   # 1 clock to register c_r = above(~mask, p)
                else:
                    # Apply removal / rollback
                    nm = (self.mask | (1 << self.sus)) & (~(1 << self.rs) if self.rsv else ALL)
                    self.mask = nm
                    if popc(nm) > max_rov or self.positions(nm) == 0:
                        self.rov = False
                    self.last_rm = self.sus
                    self.armed = True
                    self.m_lo = False
                    self.m_hi = False
                    ev_kind = "rollback" if self.rsv else "remove"
                    self.events.append((self.clk, ev_kind, self.sus, self.rs if self.rsv else self.cand))
                    self.rsv = False
                    self.pfix_c = self.PFIX_MASK
            return

        # 2) Post-mask / post-pmove pfix hold clocks:
        #    - When pfix_c > 1: repair p if invalid (1 level of above/below);
        #    - When pfix_c == 1: register c = above(~mask, p) from already-valid p (zero cascade!).
        if self.pfix_c != 0:
            if self.rov:
                if self.pfix_c > 1:
                    if not ((al >> self.p) & 1):
                        self.p = s_up if (s_up != NONE4) else s_dn
                        self.held = 0
                else:
                    self.c = self._above((~self.mask) & ALL, self.p)
            self.pfix_c -= 1
            return

        # 3) Normal active roving operation
        if not self.rov:
            return

        v_rm = False
        v_alarm = False

        # ---- roving walk ----
        if launch:
            if self.held < ((1 << 12) - 1):
                self.held += 1
            if self.held >= self.dwell:
                dir1 = self.dir
                if (at_hi if self.dir else at_lo):
                    dir1 = 0 if self.dir else 1
                self.dir = dir1
                if (s_up if dir1 else s_dn) != NONE4:
                    self.pmove = True
                    self.drain_c = self.drain_n

        # ---- mismatch collection (single global mis_in for current pair (p, c)) ----
        if mis_in:
            pair_bits = (1 << self.p) | (1 << self.c)
            if not self.coll:
                self.coll = True
                self.cand = pair_bits
                self.pa = self.p
                self.pb = self.c
                self.multi = False
                self.s_lo = False
                self.s_hi = False
                self.rv = False
                self.nsw = 0
                self.events.append((self.clk, "collect", self.p, self.c))
            else:
                self.cand &= pair_bits
                if self.p != self.pa:
                    self.multi = True

        # ---- sweep close & verdict ----
        if self.coll:
            if not self.rv:
                if self.s_lo and self.s_hi:
                    self.rv = True
                    self.rc = self.flush
            else:
                self.rc -= 1
                if self.rc == 0:
                    self.nsw += 1
                    if (not self.multi) and (self.nsw < self.sweeps):
                        self.s_lo = False
                        self.s_hi = False
                        self.rv = False
                    else:
                        self.coll = False
                        self.rv = False
                        armed_o = self.armed
                        self.armed = False
                        tv_o, tt_o, tb_o = self.tv, self.tt, self.tb
                        self.tv = False
                        if self.multi:
                            if self.cand == 0:
                                self.ndec_c = min(self.ndec_c + 1, (1 << 4) - 1)
                                if self.ndec != 0 and self.ndec_c >= self.ndec:
                                    v_alarm = True
                                    self.apend = True
                                    self.apend_why = 3  # ndec
                                    self.drain_c = self.drain_n
                                else:
                                    self.events.append((self.clk, "ndec", self.pa, self.pb))
                            else:
                                self.sus = self._enc1(self.cand)
                                self.drain_c = self.drain_n
                                self.rsv = False
                                self.ndec_c = 0
                                v_rm = True
                        elif tv_o and ((self.pa == tb_o) or (self.pb == tb_o)):
                            # Rollback: restore tt_o, remove tb_o (works for BOTH mid stages pa==tb_o AND top stage pb==tb_o
                            # because in RSR-v4P a removed stage is 100% physically bypassed!)
                            self.sus = tb_o
                            self.drain_c = self.drain_n
                            self.rsv = True
                            self.rs = tt_o
                            self.ndec_c = 0
                            v_rm = True
                        elif armed_o and (self.pa < self.last_rm) and (self.last_rm < self.pb):
                            v_alarm = True
                            self.apend = True
                            self.apend_why = 1  # span
                            self.drain_c = self.drain_n
                        elif popc(self.mask) + 1 > max_rov:
                            # Removing one more would stop roving (cannot verify single-pair!)
                            v_alarm = True
                            self.apend = True
                            self.apend_why = 2  # last-ambiguous / budget
                            self.drain_c = self.drain_n
                        else:
                            # Tentative removal of lower stage pa with partner pb (also covers {11, 12}:
                            # if 12 was faulty, {10, 12} has pb==tb_o==12 and rolls back to remove 12!)
                            self.sus = self.pa
                            self.drain_c = self.drain_n
                            self.rsv = False
                            self.ndec_c = 0
                            self.tv = True
                            self.tt = self.pa
                            self.tb = self.pb
                            v_rm = True

        if v_rm or v_alarm:
            self.pmove = False

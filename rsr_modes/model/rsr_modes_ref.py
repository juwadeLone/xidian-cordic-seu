"""RSR six-mode bit-exact, clock-accurate reference model (P1 of docs/protection_prestudy/RSR_六模式方案_v0.md;
design rsr_modes/DESIGN.md, commit 690545b2, accepted by the analysis session 2026-12-05).

Base: rsr_v4p/model/rsr4p_v2_ref.py (class Rsr4Pv2).  The controller, the comparator and the bypass/parameter
selection are copied unchanged.  What differs:
  1. Per-mode datapath (DESIGN.md sections 1-4): MU (x path), VEC (direction from the sign of y), SIG / ALPHA
     tables (13 entries), input preprocessing before R[0], output fields and rounding.  Mode CR is the v4 sine
     kernel (same X0, ATAN, fold, rounding).
  2. Placeholder option (iteration index J - ksel < 0) as the v4 RTL (g_no): shift 0, alpha 0; stage 1 uses
     ksel = rb[0] | ob as the RTL (g_ks1).  The v2 model clamps to index 0 and uses (rb + ob) & 3 at stage 1.
     Both are unreachable without a fault (DESIGN.md 3.1).
Signature taps are the v2 model's (taps="v2", the default): sq_out[j] = sig57(R[j+1]) and sq_r0 = sig57(R[0]),
all after the register.  taps="v4pre" is a diagnosis option only: v4's pre-register signature registers
(g_sq_pre for j < NST-1, g_sq_last for the last stage, sq_r0_q from the pre-register input) combined with the
v2 comparator.  That combination is neither v2 nor v4 (v4 adds the 4-phase comparator and the all-link sweep),
so its fault outcomes describe no real design; it is kept only to reproduce the P1 review diagnosis.  Without
a fault both tap options give identical signatures every cycle.
The v4 4-phase comparator, the all-link background sweep and the output-lane TMR are NOT modelled (the scheme
takes the v2 model as base); P2 compares the RTL against this model on outputs.

12-stage unprotected reference of each mode (P0 reply): ref_point(mode, inp, 12), i.e. SIG / ALPHA entries
0..11 of the 13-entry sequence (= REF[12]); P2 implements the unprotected kernel with these 12 entries.

No host paths: only the standard library.  Python >= 3.8.
"""
from __future__ import annotations

import math

NST = 13
XY_W, Z_W, SIG_W, OUT_W = 19, 18, 10, 12
ALL = (1 << NST) - 1
MAXO = (1 << (OUT_W - 1)) - 1


def wrap(v, width):
    m = 1 << width
    v &= m - 1
    return v - m if v >> (width - 1) else v


def s12(code):
    """12-bit two's complement code (0..4095) -> signed int."""
    code &= 0xFFF
    return code - 4096 if code >= 2048 else code


def _rint(v):
    return int(math.floor(v + 0.5))


# ---- tables (DESIGN.md section 2) ----
SIG_CIRC = tuple(range(13))
SIG_LIN = tuple(range(1, 14))
SIG_HYP = (1, 2, 3, 4, 4, 5, 6, 7, 8, 9, 10, 11, 12)
ALPHA_CIRC = tuple(_rint(math.atan(2.0 ** -s) / (2 * math.pi) * (1 << Z_W)) for s in SIG_CIRC)   # 1/2^18 turn
ALPHA_LIN = tuple(1 << (16 - s) for s in SIG_LIN)                                               # Q2.16, exact
ALPHA_HYP = tuple(_rint(math.atanh(2.0 ** -s) * (1 << 16)) for s in SIG_HYP)                   # Q2.16
K13 = math.prod(math.sqrt(1 + 2.0 ** (-2 * s)) for s in SIG_CIRC)
KH13 = math.prod(math.sqrt(1 - 2.0 ** (-2 * s)) for s in SIG_HYP)
X0_CR = _rint(MAXO * (1 << 6) / K13)     # 79555 = 19'h136c3 (v4)
X0_HR = _rint((1 << 17) / KH13)          # 158269

# mode: mu, vec, sig, alpha, inputs (port names used), outputs ((field, shift), ...)
MODES = {
    "CR": dict(mu=1, vec=0, sig=SIG_CIRC, alpha=ALPHA_CIRC, ins=("z",), outs=(("y", 6),)),
    "CV": dict(mu=1, vec=1, sig=SIG_CIRC, alpha=ALPHA_CIRC, ins=("x", "y"), outs=(("x", 7), ("z", 6))),
    "LR": dict(mu=0, vec=0, sig=SIG_LIN, alpha=ALPHA_LIN, ins=("x", "y", "z"), outs=(("y", 7),)),
    "LV": dict(mu=0, vec=1, sig=SIG_LIN, alpha=ALPHA_LIN, ins=("x", "y"), outs=(("z", 6),)),
    "HR": dict(mu=-1, vec=0, sig=SIG_HYP, alpha=ALPHA_HYP, ins=("z",), outs=(("x", 7), ("y", 7))),
    "HV": dict(mu=-1, vec=1, sig=SIG_HYP, alpha=ALPHA_HYP, ins=("x", "y"), outs=(("x", 6), ("z", 6))),
}
MODE_ORDER = ("CR", "CV", "LR", "LV", "HR", "HV")
FIELD = {"x": 0, "y": 1, "z": 2}


def preprocess(mode, inp):
    """inp = (x_code, y_code, z_code), 12-bit codes (unused ports ignored).  Returns R[0] = (x0, y0, z0, f).
    DESIGN.md section 4: Q1.11 inputs, x/y << 6 into Q2.17, z << 5 into Q2.16; CR: v4 quadrant fold of the
    unsigned phase code on port z; HR: x0 = X0h; vectoring modes: no preprocessing, z0 = 0."""
    xc, yc, zc = inp
    if mode == "CR":
        p = zc & 0xFFF
        q = p >> 10
        zq = (p, 2048 - p, p - 2048, 4096 - p)[q]
        return X0_CR, 0, zq << 6, 1 if q >= 2 else 0
    if mode == "HR":
        return X0_HR, 0, s12(zc) << 5, 0
    if mode == "LR":
        return s12(xc) << 6, s12(yc) << 6, s12(zc) << 5, 0
    return s12(xc) << 6, s12(yc) << 6, 0, 0        # CV, LV, HV


def stage_op(md, x, y, z, it):
    """One stage: iteration index it (it < 0: v4 placeholder, shift 0, alpha 0).  DESIGN.md section 1 table."""
    if it >= 0:
        s, al = md["sig"][it], md["alpha"][it]
    else:
        s, al = 0, 0
    dn = (y >= 0) if md["vec"] else (z < 0)          # True: d = -1 (RTL dir = 1)
    ys, xs = y >> s, x >> s
    mu = md["mu"]
    if mu == 1:
        xf = x + ys if dn else x - ys
    elif mu == -1:
        xf = x - ys if dn else x + ys
    else:
        xf = x
    yf = y - xs if dn else y + xs
    zf = z + al if dn else z - al
    return wrap(xf, XY_W), wrap(yf, XY_W), wrap(zf, Z_W)


def rnd_sat(v, s):
    r = (v + (1 << (s - 1))) >> s
    return max(-MAXO, min(MAXO, r))


def out_words(mode, reg):
    """Output fields of the selected register (x, y, z, f): tuple of signed 12-bit values (o_q0[, o_q1])."""
    md = MODES[mode]
    res = []
    for fld, sh in md["outs"]:
        r = rnd_sat(reg[FIELD[fld]], sh)
        if mode == "CR" and reg[3]:
            r = -r
        res.append(r)
    return tuple(res)


def ref_point(mode, inp, n):
    """Datapath-only reference: n iterations (prefix of the 13-entry sequence), output words."""
    md = MODES[mode]
    x, y, z, f = preprocess(mode, inp)
    for i in range(n):
        x, y, z = stage_op(md, x, y, z, i)
    return out_words(mode, (x, y, z, f))


def sig57(x, y, z, f):
    """Stride-10 mod-10 XOR signature of {f, z[17:0], y[18:0], x[18:0]} (v4 sig57)."""
    w = ((f & 1) << 56) | ((z & ((1 << Z_W) - 1)) << 38) | ((y & ((1 << XY_W) - 1)) << 19) | (x & ((1 << XY_W) - 1))
    s = 0
    k = 0
    while w:
        if w & 1:
            s ^= 1 << (k % SIG_W)
        w >>= 1
        k += 1
    return s


def popc(v):
    return bin(v & ALL).count("1")


def positions(mask):
    act = (~mask) & ALL
    hi = 0
    out = 0
    for j in range(NST - 1, -1, -1):
        if ((act >> j) & 1) and hi:
            out |= (1 << j)
        if (act >> j) & 1:
            hi = 1
    return out


def top_ptop_sel(mask):
    t = 0 if not ((mask >> 12) & 1) else (1 if not ((mask >> 11) & 1) else 2)
    if not ((mask >> 12) & 1):
        pt = 0 if not ((mask >> 11) & 1) else (1 if not ((mask >> 10) & 1) else 2)
    elif not ((mask >> 11) & 1):
        pt = 1 if not ((mask >> 10) & 1) else 2
    else:
        pt = 2
    return t, pt


class RsrModes:
    """Clock-for-clock model; controller identical to rsr4p_v2_ref.Rsr4Pv2.

    Fault hooks (as the v2 model, plus):
      fault_fn(ctx): ctx keys a_in, sq_out, v_out, sq_r0, v_r0, p, c, u, uv, top, ptop, byp, mask, rov_eff;
        it may set ctx["post_sa"](sa, va), ctx["post_rot"](R_next), ctx["post_cmp"](...).
      reg_fault(R) -> R: applied to the register outputs R[0..NST] read in this cycle (register-output
        stuck-at faults; with taps="v2" also seen by the signatures, which are taken after the register).
    """

    def __init__(self, mode="CR", r_max=2, stop_at_rmax=0, flush=16, drain=16, sweeps=1, ndec=2, dwell_fixed=0,
                 taps="v2"):
        if taps not in ("v2", "v4pre"):
            raise ValueError(taps)
        self.taps = taps
        self.mode = mode
        self.md = MODES[mode]
        self.r_max = r_max
        self.stop_at_rmax = stop_at_rmax
        self.nopt = r_max + 2
        self.max_rov = (r_max - 1) if stop_at_rmax else r_max
        self.pfix_mask = self.nopt - 1
        self.flush = flush
        self.drain = drain
        self.sweeps = sweeps
        self.ndec = ndec
        self.dwell_fixed = dwell_fixed
        self.hw_max = (1 << (9 if dwell_fixed else 12)) - 1
        self.nw_max = (1 << (1 if ndec < 2 else (ndec.bit_length()))) - 1
        self.nout = len(self.md["outs"])
        self.reset()

    def reset(self):
        x0 = X0_CR if self.mode == "CR" else (X0_HR if self.mode == "HR" else 0)
        self.R = [(x0, 0, 0, 0, 0)] + [(0, 0, 0, 0, 0) for _ in range(NST)]
        self.sq_reg = [0] * (NST - 1)
        self.vq_reg = [0] * (NST - 1)
        self.sq_r0_q = sig57(x0, 0, 0, 0)
        self.v_r0_q = 0
        self.rb_r = [0] * NST
        self.out_q = (0,) * self.nout
        self.valid_q = 0
        self.mis_out_r = 0
        self.mis_ap_r = 0
        self.mis_ac_r = 0
        self.mis_top_r = 0
        self.reset_ctrl()

    def reset_ctrl(self):
        self.mask = 0
        self.rm_cnt = 0
        self.cand_a = 0
        self.cand_b = 0
        self.p = 0
        self.c_r = 1
        self.u_r = 0
        self.uv_r = 0
        self.top_r = 0
        self.ptop_r = 0
        self.sus = 0
        self.pa = 0
        self.pb = 0
        self.tt = 0
        self.tb = 0
        self.ndec_c = 0
        self.dir_up = 1
        self.roving = 1
        self.coll = 0
        self.rv = 0
        self.alarm = 0
        self.armed = 0
        self.tv = 0
        self.rsv = 0
        self.s_lo = 0
        self.s_hi = 0
        self.m_lo = 0
        self.m_hi = 0
        self.pmove = 0
        self.apend = 0
        self.apend_why = 0
        self.alarm_why = 0
        self.pfix_c = 0
        self.held = 0
        self.rc = 0
        self.drain_c = 0
        self.nsw = 0

    def ready(self, en):
        if not en:
            return 1
        return 1 if (self.drain_c == 0 and self.pfix_c == 0) else 0

    def n_act(self):
        return NST - popc(self.mask) - (1 if self.roving else 0)

    def step(self, i_valid, inp, en=1, dwell=16, clear=0, force_load=0, force_mask=0,
             ce=1, fault_fn=None, reg_fault=None):
        """inp = (x_code, y_code, z_code).  Returns (valid_q, out_q tuple) after the edge."""
        rdy = self.ready(en)
        launch = 1 if (ce and i_valid and rdy) else 0
        R = self.R if reg_fault is None else reg_fault(list(self.R))

        # ---- Controller combinational (unchanged from Rsr4Pv2) ----
        dwell_v = 256 if self.dwell_fixed else (dwell << 4)
        top_idx = 12 if self.top_r == 0 else (11 if self.top_r == 1 else 10)
        ptop_idx = 11 if self.ptop_r == 0 else (10 if self.ptop_r == 1 else 9)
        top_nx, ptop_nx = top_ptop_sel(self.mask)

        al = positions(self.mask)
        v_up = ((~self.mask) & ALL) if (self.pfix_c == 1) else al
        w_up = v_up >> self.p
        w_dn = (al << 3) >> self.p
        al_p = (w_dn >> 3) & 1
        du = 1 if ((w_up >> 1) & 1) else (2 if ((w_up >> 2) & 1) else (3 if ((w_up >> 3) & 1) else 0))
        dd = 1 if ((w_dn >> 2) & 1) else (2 if ((w_dn >> 1) & 1) else (3 if (w_dn & 1) else 0))
        at_hi = 1 if du == 0 else 0
        at_lo = 1 if dd == 0 else 0
        s_up = (self.p + du) & 0xF
        s_dn = (self.p - dd) & 0xF

        nm = (self.mask | (1 << self.sus)) & (((~(1 << self.tt)) & ALL) if self.rsv else ALL)

        mis_link_eff = self.uv_r if (self.mis_ap_r and self.mis_ac_r) else (self.mis_ap_r or self.mis_ac_r)
        mis_any = self.mis_out_r or mis_link_eff or self.mis_top_r
        collect_en = (
            self.roving and mis_any and (
                (self.drain_c == 0 and self.pfix_c == 0) or (self.drain_c != 0 and self.pmove)
            )
        )

        n_mask = self.mask; n_rm = self.rm_cnt
        n_ca = self.cand_a; n_cb = self.cand_b
        n_p = self.p; n_c = self.c_r; n_u = self.u_r; n_uv = self.uv_r
        n_top = self.top_r; n_ptop = self.ptop_r
        n_sus = self.sus; n_pa = self.pa; n_pb = self.pb; n_tt = self.tt; n_tb = self.tb
        n_ndec = self.ndec_c; n_dir = self.dir_up; n_rov = self.roving
        n_coll = self.coll; n_rv = self.rv; n_alarm = self.alarm; n_armed = self.armed
        n_tv = self.tv; n_rsv = self.rsv
        n_slo = self.s_lo; n_shi = self.s_hi; n_mlo = self.m_lo; n_mhi = self.m_hi
        n_pmove = self.pmove; n_apend = self.apend
        n_apwhy = self.apend_why; n_awhy = self.alarm_why
        n_pfix = self.pfix_c; n_held = self.held; n_rc = self.rc; n_drain = self.drain_c; n_nsw = self.nsw
        v_rm = 0; v_alarm = 0

        link_s = self.u_r if (self.mis_ap_r and self.mis_ac_r) else (self.p if self.mis_ap_r else self.c_r)

        if collect_en:
            if mis_link_eff:
                if not n_coll:
                    n_coll = 1; n_ca = 1; n_cb = 0; n_pa = link_s; n_pb = 0
                    n_slo = 0; n_shi = 0; n_rv = 0; n_nsw = 0
                else:
                    n_ca = n_ca & (1 if n_pa == link_s else 0)
                    n_cb = n_cb & (1 if n_pb == link_s else 0)
            if self.mis_out_r:
                if not n_coll:
                    n_coll = 1; n_ca = 1; n_cb = 1; n_pa = self.p; n_pb = self.c_r
                    n_slo = 0; n_shi = 0; n_rv = 0; n_nsw = 0
                else:
                    n_ca = n_ca & (1 if (n_pa == self.p or n_pa == self.c_r) else 0)
                    n_cb = n_cb & (1 if (n_pb == self.p or n_pb == self.c_r) else 0)
            if self.mis_top_r:
                if not n_coll:
                    n_coll = 1; n_ca = 1; n_cb = 1; n_pa = ptop_idx; n_pb = top_idx
                    n_slo = 0; n_shi = 0; n_rv = 0; n_nsw = 0
                else:
                    n_ca = n_ca & (1 if (n_pa == ptop_idx or n_pa == top_idx) else 0)
                    n_cb = n_cb & (1 if (n_pb == ptop_idx or n_pb == top_idx) else 0)

        if self.drain_c != 0:
            n_drain = self.drain_c - 1
            if self.drain_c == 1:
                if self.apend:
                    n_alarm = 1; n_awhy = self.apend_why; n_rov = 0; n_apend = 0
                elif self.pmove:
                    if n_coll:
                        n_slo = n_slo | at_lo
                        n_shi = n_shi | at_hi
                    elif self.armed:
                        n_mlo = self.m_lo | at_lo
                        n_mhi = self.m_hi | at_hi
                        if (self.m_lo | at_lo) and (self.m_hi | at_hi):
                            n_armed = 0; n_tv = 0
                    n_p = s_up if self.dir_up else s_dn
                    n_held = 0; n_pmove = 0; n_pfix = 1
                else:
                    n_mask = nm
                    if not self.rsv:
                        if self.rm_cnt < 3:
                            n_rm = self.rm_cnt + 1
                        if self.rm_cnt >= self.max_rov:
                            n_rov = 0
                    n_armed = 1; n_mlo = 0; n_mhi = 0; n_rsv = 0; n_pfix = self.pfix_mask
        elif self.pfix_c != 0:
            if self.roving:
                if self.pfix_c > 1:
                    if not al_p:
                        n_p = s_up if (not at_hi) else s_dn
                        n_held = 0
                else:
                    n_c = s_up
                    n_u = 0 if at_lo else s_dn
                    n_uv = 0 if at_lo else 1
                    n_top = top_nx
                    n_ptop = ptop_nx
            n_pfix = self.pfix_c - 1
        elif self.roving:
            if launch:
                held1 = self.held if (self.held == self.hw_max) else (self.held + 1)
                n_held = held1
                if held1 >= dwell_v:
                    dir1 = (1 - self.dir_up) if (at_hi if self.dir_up else at_lo) else self.dir_up
                    n_dir = dir1
                    if (not at_hi) if dir1 else (not at_lo):
                        n_pmove = 1
                        n_drain = self.drain

            if n_coll:
                if not n_rv:
                    if n_slo and n_shi:
                        n_rv = 1
                        n_rc = self.flush
                else:
                    n_rc = self.rc - 1
                    if self.rc == 1:
                        n_nsw = (self.nsw + 1) & 3
                        if (n_ca and n_cb) and (self.nsw + 1 < self.sweeps):
                            n_slo = 0; n_shi = 0; n_rv = 0
                        else:
                            n_coll = 0; n_rv = 0
                            armed_o = self.armed; n_armed = 0
                            tv_o = self.tv; tb_o = self.tb; n_tv = 0
                            if (not n_ca) and (not n_cb):
                                n_ndec = self.ndec_c if (self.ndec_c == self.nw_max) else (self.ndec_c + 1)
                                if self.ndec != 0 and n_ndec >= self.ndec:
                                    v_alarm = 1; n_apend = 1; n_apwhy = 3; n_drain = self.drain
                            elif (n_ca ^ n_cb):
                                pick_s = n_pb if n_cb else n_pa
                                if tv_o and (pick_s == tb_o):
                                    n_sus = tb_o; n_drain = self.drain; n_rsv = 1; n_ndec = 0; v_rm = 1
                                elif self.rm_cnt >= self.r_max:
                                    v_alarm = 1; n_apend = 1; n_apwhy = 2; n_drain = self.drain
                                else:
                                    n_sus = pick_s; n_drain = self.drain; n_rsv = 0; n_ndec = 0; v_rm = 1
                            else:
                                if tv_o and (n_pa == tb_o or n_pb == tb_o):
                                    n_sus = tb_o; n_drain = self.drain; n_rsv = 1; n_ndec = 0; v_rm = 1
                                elif armed_o and (n_pa < self.sus) and (self.sus < n_pb):
                                    v_alarm = 1; n_apend = 1; n_apwhy = 1; n_drain = self.drain
                                elif self.rm_cnt >= self.r_max:
                                    v_alarm = 1; n_apend = 1; n_apwhy = 2; n_drain = self.drain
                                else:
                                    n_sus = n_pa; n_drain = self.drain; n_rsv = 0; n_ndec = 0
                                    n_tv = 1; n_tt = n_pa; n_tb = n_pb; v_rm = 1
            if v_rm or v_alarm:
                n_pmove = 0

        # ---- Datapath combinational ----
        rov_eff = 1 if (en and self.roving) else 0
        byp = self.mask | ((1 << self.p) if rov_eff else 0)

        sel_out = 0 if not ((byp >> 12) & 1) else (1 if not ((byp >> 11) & 1) else (2 if not ((byp >> 10) & 1) else 3))
        o_reg = R[NST - sel_out]
        n_out = out_words(self.mode, o_reg[:4])
        n_val = o_reg[4]

        rb_q = [0] + self.rb_r[1:]
        rb_out = [min(3, rb_q[j] + ((self.mask >> j) & 1)) for j in range(NST)]

        if self.taps == "v2":
            # v2 model: all signatures from the register outputs as read this cycle
            sq_r0 = sig57(*R[0][:4])
            v_r0 = R[0][4]
            sq_out = [sig57(*R[j + 1][:4]) for j in range(NST)]
            v_out = [R[j + 1][4] for j in range(NST)]
        else:
            # diagnosis only: v4 pre-register sq registers (j < NST-1), last stage post-register, R[0] separate
            sq_r0 = self.sq_r0_q
            v_r0 = self.v_r0_q
            sq_out = [self.sq_reg[j] for j in range(NST - 1)] + [sig57(*R[NST][:4])]
            v_out = [self.vq_reg[j] for j in range(NST - 1)] + [R[NST][4]]

        a_in = [None] * NST
        for j in range(NST):
            if j == 0:
                sel = 0
            elif j == 1:
                sel = 1 if ((byp >> 0) & 1) else 0
            elif j == 2:
                sel = 0 if not ((byp >> 1) & 1) else (1 if not ((byp >> 0) & 1) else 2)
            else:
                b1 = (byp >> (j - 1)) & 1
                b2 = (byp >> (j - 2)) & 1
                b3 = (byp >> (j - 3)) & 1
                sel = 0 if not b1 else (1 if not b2 else (2 if not b3 else 3))
            a_in[j] = R[j - sel]

        ctx = {
            "a_in": a_in, "sq_out": sq_out, "v_out": v_out, "sq_r0": sq_r0, "v_r0": v_r0,
            "p": self.p, "c": self.c_r, "u": self.u_r, "uv": self.uv_r,
            "top": top_idx, "ptop": ptop_idx, "byp": byp, "mask": self.mask, "rov_eff": rov_eff,
        }
        if fault_fn is not None:
            fault_fn(ctx)
        a_in = ctx["a_in"]; sq_out = ctx["sq_out"]; v_out = ctx["v_out"]
        sq_r0 = ctx["sq_r0"]; v_r0 = ctx["v_r0"]

        sa = [sig57(*a_in[j][:4]) for j in range(NST)]
        va = [a_in[j][4] for j in range(NST)]
        if fault_fn is not None and "post_sa" in ctx:
            ctx["post_sa"](sa, va)

        R_next = [None] * (NST + 1)
        x0, y0, z0, f0 = preprocess(self.mode, inp)
        R_next[0] = (x0, y0, z0, f0, launch)
        for j in range(NST):
            ob_j = 1 if (rov_eff and (self.p < j)) else 0
            if j == 0:
                ksel = 0
            elif j == 1:
                ksel = (rb_q[1] | ob_j) & 1                 # v4 g_ks1
            else:
                ksel = (rb_q[j] + ob_j) & 3
            ax, ay, az, an, av = a_in[j]
            nx, ny, nz = stage_op(self.md, ax, ay, az, j - ksel)
            R_next[j + 1] = (nx, ny, nz, an, av)
        if fault_fn is not None and "post_rot" in ctx:
            ctx["post_rot"](R_next)

        active_cmp = 1 if (rov_eff and self.pfix_c == 0) else 0
        sq_p, v_p = sq_out[self.p], v_out[self.p]
        sq_c, v_c = sq_out[self.c_r], v_out[self.c_r]
        sq_u = sq_out[self.u_r] if self.uv_r else sq_r0
        v_u = v_out[self.u_r] if self.uv_r else v_r0
        sq_pt, v_pt = sq_out[ptop_idx], v_out[ptop_idx]

        n_mis_out = 1 if (active_cmp and (v_p or v_c) and ((v_p != v_c) or (sq_p != sq_c))) else 0
        n_mis_ap = 1 if (active_cmp and (v_u or va[self.p]) and ((v_u != va[self.p]) or (sq_u != sa[self.p]))) else 0
        n_mis_ac = 1 if (active_cmp and (v_u or va[self.c_r]) and ((v_u != va[self.c_r]) or (sq_u != sa[self.c_r]))) else 0
        n_mis_top = 1 if (active_cmp and (self.c_r != top_idx) and (v_pt or va[top_idx]) and ((v_pt != va[top_idx]) or (sq_pt != sa[top_idx]))) else 0
        if fault_fn is not None and "post_cmp" in ctx:
            n_mis_out, n_mis_ap, n_mis_ac, n_mis_top = ctx["post_cmp"](n_mis_out, n_mis_ap, n_mis_ac, n_mis_top)

        # ---- Sequential updates ----
        for j in range(1, NST):
            self.rb_r[j] = rb_out[j - 1]
        if ce:
            self.R = R_next
            for j in range(NST - 1):
                self.sq_reg[j] = sig57(*R_next[j + 1][:4])
            self.sq_r0_q = sig57(x0, y0, z0, f0)
            self.out_q = n_out
            self.valid_q = n_val
        if ce:
            for j in range(NST - 1):
                self.vq_reg[j] = R_next[j + 1][4]
            self.v_r0_q = launch

        if clear or force_load:
            self.mis_out_r = 0; self.mis_ap_r = 0; self.mis_ac_r = 0; self.mis_top_r = 0
        elif ce:
            self.mis_out_r = n_mis_out; self.mis_ap_r = n_mis_ap; self.mis_ac_r = n_mis_ac; self.mis_top_r = n_mis_top

        if clear:
            self.reset_ctrl()
        elif force_load:
            fm = force_mask & ALL
            fpc = popc(fm)
            self.mask = fm
            self.rm_cnt = 3 if fpc > 3 else fpc
            self.roving = 1 if (fpc <= self.max_rov) else 0
            self.held = 0; self.coll = 0; self.rv = 0; self.drain_c = 0
            self.pmove = 0; self.apend = 0; self.apend_why = 0
            self.armed = 0; self.tv = 0; self.rsv = 0; self.ndec_c = 0
            self.alarm = 0; self.alarm_why = 0; self.pfix_c = self.pfix_mask
        elif ce and en:
            self.mask = n_mask; self.rm_cnt = n_rm
            self.cand_a = n_ca; self.cand_b = n_cb
            self.p = n_p; self.c_r = n_c; self.u_r = n_u; self.uv_r = n_uv
            self.top_r = n_top; self.ptop_r = n_ptop
            self.sus = n_sus; self.pa = n_pa; self.pb = n_pb; self.tt = n_tt; self.tb = n_tb
            self.ndec_c = n_ndec; self.dir_up = n_dir; self.roving = n_rov
            self.coll = n_coll; self.rv = n_rv; self.alarm = n_alarm; self.armed = n_armed
            self.tv = n_tv; self.rsv = n_rsv
            self.s_lo = n_slo; self.s_hi = n_shi; self.m_lo = n_mlo; self.m_hi = n_mhi
            self.pmove = n_pmove; self.apend = n_apend
            self.apend_why = n_apwhy; self.alarm_why = n_awhy
            self.pfix_c = n_pfix; self.held = n_held; self.rc = n_rc; self.drain_c = n_drain; self.nsw = n_nsw

        return self.valid_q, self.out_q

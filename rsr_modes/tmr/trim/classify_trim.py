#!/usr/bin/env python3
# classify_trim.py — task 20261206-lab-rsr-modes-tmrtrim, A segment.
# Builds the trim table from read-only netlist queries of the six P3 U-<mode>
# routed.dcp files (seq.tsv / pins.tsv produced by query_u_netlist.tcl),
# the P3 synthesis logs (method 2, boundary 0 only), and the bit-accurate
# model (method 3: constancy scan + sensitivity test).
#
# Usage: python3 classify_trim.py <qdir> <refdir> <srcdir> <outdir>
#   qdir   : work/q containing <MODE>/seq.tsv, <MODE>/pins.tsv
#   refdir : work/ref containing U_<MODE>_impl_hier.rpt and U_<MODE>_ooc.log
#   srcdir : repo root (rsr_modes/model, rsr_modes/sim/vectors_modes)
#   outdir : results/A/trim
#
# Outputs: trim_table.tsv, trim_summary.tsv, cr_vs_tc2.txt, checks.txt,
#          unmapped_cells.tsv, undecided.tsv (must be empty at the end).
# Exit 2 if any stop condition triggers or a bit remains unclassifiable.

import sys, re, os
from collections import defaultdict

sys.path.insert(0, os.path.join(sys.argv[3], "rsr_modes", "model"))
import rsr_modes_ref as ref

MODES = ["CR", "CV", "LR", "LV", "HR", "HV"]
WIDTH = {"x": 19, "y": 19, "z": 18, "neg": 1, "v": 1}

VOTED_B0 = {"CR": ["z", "neg", "v"], "CV": ["x", "y", "v"], "LR": ["x", "y", "z", "v"],
            "LV": ["x", "y", "v"], "HR": ["z", "v"], "HV": ["x", "y", "v"]}
VOTED_MID_CR = ["x", "y", "z", "neg", "v"]
VOTED_MID_NC = ["x", "y", "z", "v"]
VOTED_B12 = {"CR": ["y", "neg", "v"], "CV": ["x", "z", "v"], "LR": ["y", "v"],
             "LV": ["z", "v"], "HR": ["x", "y", "v"], "HV": ["x", "z", "v"]}

def voted_fields(mode, b):
    if b == 0:  return VOTED_B0[mode]
    if b == 12: return VOTED_B12[mode]
    return VOTED_MID_CR if mode == "CR" else VOTED_MID_NC

# card section 0 table: known non-constant merged bits (all boundary 0)
CARD_ALIAS = {
    "CR": set(),
    "CV": {("x",17,18),("y",17,18)}, "LV": {("x",17,18),("y",17,18)},
    "HV": {("x",17,18),("y",17,18)},
    "LR": {("x",17,18),("y",17,18),("z",16,17)},
    "HR": {("z",16,17)},
}

# output rounding shifts per mode/field (model MODES outs)
OUTSHIFT = {m: {f: s for f, s in ref.MODES[m]["outs"]} for m in MODES}
SIG = {m: ref.MODES[m]["sig"] for m in MODES}
MU = {m: ref.MODES[m]["mu"] for m in MODES}
VEC = {m: ref.MODES[m]["vec"] for m in MODES}

STOPS = []
def stop(msg): STOPS.append(msg)

# ---------- parsers ----------

def parse_seq(path):
    kept, unmapped = {}, []
    with open(path) as f:
        next(f)
        for line in f:
            name, refn, fld, bit = line.rstrip("\n").split("\t")
            if "/u_out/" in name:
                continue
            m = re.match(r"u_dut/g_st\[(\d+)\]\.u_st/q_(x|y|z|neg|v)_reg(?:\[(\d+)\])?$", name)
            if m:
                kept[(int(m.group(1)) + 1, m.group(2),
                      int(m.group(3)) if m.group(3) is not None else 0)] = name
                continue
            m = re.match(r"u_dut/(x0|y0|z0|neg0|v0)_reg(?:\[(\d+)\])?$", name)
            if m:
                fmap = {"x0":"x","y0":"y","z0":"z","neg0":"neg","v0":"v"}
                kept[(0, fmap[m.group(1)],
                      int(m.group(2)) if m.group(2) is not None else 0)] = name

                continue
            unmapped.append((name, refn))
    return kept, unmapped

def parse_pins(path):
    d = {}
    with open(path) as f:
        next(f)
        for line in f:
            pin, net, drv_pin, drv_ref, drv_cell, nl = line.rstrip("\n").split("\t")
            d[pin] = dict(net=net, drv_pin=drv_pin, drv_ref=drv_ref,
                          drv_cell=drv_cell, nloads=int(nl) if nl != "-" else -1)
    return d

def consumer_pin(b, field, k):
    if b <= 11:
        st = f"u_dut/g_st[{b}].u_st"
        return f"{st}/in0_{field}" if field in ("neg", "v") else f"{st}/in0_{field}[{k}]"
    st = "u_dut/u_out"
    if field == "neg": return f"{st}/n12"
    if field == "v":   return f"{st}/v12"
    return f"{st}/{field}12[{k}]"

def cell_to_bit(drv_cell):
    m = re.match(r"u_dut/g_st\[(\d+)\]\.u_st/q_(x|y|z|neg|v)_reg(?:\[(\d+)\])?$", drv_cell)
    if m:
        return (int(m.group(1)) + 1, m.group(2),
                int(m.group(3)) if m.group(3) is not None else 0)
    m = re.match(r"u_dut/(x0|y0|z0|neg0|v0)_reg(?:\[(\d+)\])?$", drv_cell)
    if m:
        fmap = {"x0":"x","y0":"y","z0":"z","neg0":"neg","v0":"v"}
        return (0, fmap[m.group(1)], int(m.group(2)) if m.group(2) is not None else 0)
    return None

def bit_to_b0cell(field, k):
    fmap = {"x":"x0","y":"y0","z":"z0","neg":"neg0","v":"v0"}
    base = f"u_dut/{fmap[field]}_reg"
    return base if field in ("neg", "v") else f"{base}[{k}]"

def parse_impl_ff(path):
    ff = {}
    with open(path) as f:
        for line in f:
            if not line.startswith("|"):
                continue
            cols = [c.strip() for c in line.split("|")]
            if len(cols) < 10 or cols[1] in ("Instance", ""):
                continue
            if cols[2] == "Module" or cols[7] == "FFs":
                continue
            try:
                ff[cols[1]] = int(cols[7])
            except ValueError:
                pass
    return ff

def parse_log(path):
    """-> merge: src cell -> (tgt cell, lineno); const0: cell -> lineno"""
    merge, const0 = {}, {}
    with open(path, errors="replace") as f:
        for ln, line in enumerate(f, 1):
            m = re.search(r"\[Synth 8-(?:3886|4471)\] merging instance '([^']+)' \([A-Z0-9]+\) to '([^']+)'", line)
            if m:
                merge[m.group(1).replace("\\", "")] = (m.group(2).replace("\\", ""), ln)
            m = re.search(r"\[Synth 8-3333\] propagating constant 0 across sequential element \(([^)]+)\)", line)
            if m:
                const0[m.group(1).strip().replace("\\", "")] = ln
    return merge, const0

def log_chain(merge, const0, cell, kept_b0_cells):
    """trace merge chain; -> ('const0', chain) or ('alias', target_bit) or None"""
    chain = []
    cur = cell
    seen = set()
    while cur in merge and cur not in seen:
        seen.add(cur)
        nxt, ln = merge[cur]
        chain.append(f"{cur}->{nxt} (ooc.log:{ln})")
        cur = nxt
    if cur in const0:
        return ("const0", ";".join(chain) + f"=>const0 (ooc.log:{const0[cur]})")
    tb = cell_to_bit(cur)
    if tb is not None and tb[0] == 0 and cur in kept_b0_cells:
        return ("alias", tb, ";".join(chain))
    return None

# ---------- model scan / sensitivity ----------

def load_vectors(srcdir, mode):
    vecs = []
    names = [f"{mode}_in.txt"]
    if mode in ("CV", "LV", "HV"):
        names.append(f"{mode}OOR_in.txt")   # all vectors of the mode, incl. OOR group (as in H1T)
    for nm in names:
        with open(os.path.join(srcdir, "rsr_modes", "sim", "vectors_modes", nm)) as f:
            for line in f:
                line = line.strip()
                if line:
                    vecs.append(tuple(int(t, 16) for t in line.split()))
    return vecs

def boundaries(mode, vecs):
    """-> list per vector: list of (x,y,z) for R[0..12]; plus baseline outputs"""
    md = ref.MODES[mode]
    out = []
    for inp in vecs:
        x, y, z, fneg = ref.preprocess(mode, inp)
        rows = [(x, y, z)]
        for j in range(12):
            x, y, z = ref.stage_op(md, x, y, z, j)
            rows.append((x, y, z))
        out.append((rows, ref.out_words(mode, rows[12] + (fneg,)), fneg))
    return out

def const_scan(mode, bdata, bits):
    """bits: list of (b, field, k) -> dict bit -> None (non-const) or 0/1"""
    fi = {"x": 0, "y": 1, "z": 2}
    acc = {t: [0, 0] for t in bits}
    for rows, _, _f in bdata:
        for (b, fld, k) in bits:
            v = (rows[b][fi[fld]] >> k) & 1
            acc[(b, fld, k)][0] |= v
            acc[(b, fld, k)][1] |= 1 - v
    return {t: (None if (a[0] and a[1]) else a[0]) for t, a in acc.items()}

def sensitivity(mode, bdata, b, fld, k):
    """flip bit k of field fld at boundary b for all vectors; True if outputs never change"""
    md = ref.MODES[mode]
    fi = {"x": 0, "y": 1, "z": 2}[fld]
    for rows, base_out, fneg in bdata:
        rr = list(rows[b])
        rr[fi] ^= 1 << k
        x, y, z = rr
        for j in range(b, 12):
            x, y, z = ref.stage_op(md, x, y, z, j)
        if ref.out_words(mode, (x, y, z, fneg)) != base_out:
            return False
    return True

# ---------- structural unread reasons ----------

def const_origin(mode, b, fld, k, c):
    """short structural note on where the constant comes from"""
    md = ref.MODES[mode]
    if fld == "x" and MU[mode] == 0:
        return ("linear mu=0: x never modified by stages (xf=x); input scaling xq<<6 fixes "
                "bits 0..5 to 0 and bits 17..18 to the sign extension of the 12-bit input")
    if fld == "z":
        if k == 0:
            par = 0
            for j in range(b):
                par ^= md["alpha"][j] & 1
            return (f"z-input scaled (<<6 or <<5) fixes bit0=0 at R[0]; stage update z±alpha[j] "
                    f"flips bit0 iff alpha[j] odd; cumulative alpha parity over stages 0..{b-1} "
                    f"is {par}, hence bit0 constant {c}")
        tz = []
        for a in md["alpha"]:
            t, v = 0, a
            if v == 0:
                tz.append(18)
                continue
            while not (v & 1):
                v >>= 1; t += 1
            tz.append(t)
        return (f"z-input scaling zeros plus alpha trailing zeros {tz} keep bit {k} at 0 "
                f"through the first stages; once nonzero low bits enter, they never reach back "
                f"to bit {k} (adds only propagate carries upward)")
    return "input scaling / sign extension of the 12-bit quadrant-folded inputs"

def unread_reason(mode, b, fld, k):
    """structural reason why the consumer of boundary b never reads this bit."""
    s12 = OUTSHIFT[mode].get(fld)
    if b == 12:
        return (f"out_lane rounding rnd_sat(v,{s12}) = (v+2^{s12-1})>>{s12}: "
                f"bits < {s12-1} of the field never influence the output words; bit {k} < {s12-1}")
    outs = {f for f, _ in ref.MODES[mode]["outs"]}
    sig = SIG[mode][b]          # shift amount of stage b (J=b)
    dead = fld not in outs      # field dead at the final boundary
    xout = "x" in outs          # x is an output field
    yout = "y" in outs          # y is an output field
    zout = "z" in outs          # z is an output field
    last = (b == 11)            # final stage: outputs x12/y12/z12 dead unless in outs
    if mode in ("LR", "LV") and fld == "x" and MU[mode] == 0:
        if last and not yout:
            return (f"linear mode mu=0: xf=x (x never modified); at the final stage x is read only "
                    f"as xsh=x>>>{sig} feeding the y update, but y12 is not an output field of "
                    f"{mode} (outputs: z only), so the final y update is dead and no bit of x is "
                    f"read at stage {b}")
        return (f"linear mode mu=0: xf=x (x never modified); x is read only as xsh=x>>>{sig} at "
                f"stage {b}, so bits < {sig} are never read; bit {k} < {sig}")
    if fld == "z" and VEC[mode] == 0 and dead:
        return (f"rotation mode: z12 is not an output field of {mode}; stage {b} reads z only "
                f"through the direction bit sign z[17] (dn = z<0); zf=z±alpha is a dead end; "
                f"bit {k} != 17 unread")
    if fld == "y" and VEC[mode] == 1 and dead:
        if last and not xout:
            if MU[mode] == 0:
                return (f"linear vectoring mode mu=0: x is never modified (d_x = a_x), so ysh "
                        f"feeds no x update at all; bits of y at the final stage are read only "
                        f"through the direction bit sign y[18] and by y's own update y∓xsh, but "
                        f"y12 is not an output field of {mode} (outputs: z only), so the final "
                        f"y update is dead; bit {k} != 18 unread")
            return (f"vectoring mode: at the final stage y is read only through the direction bit "
                    f"sign y[18] and as ysh=y>>>{sig} feeding the x update, but x12 is not an "
                    f"output field of {mode} (outputs: z only), so the final x update is dead; "
                    f"bit {k} != 18 unread")
        if k < sig:
            return (f"vectoring mode: y12 is not an output field of {mode}; stage {b} reads y "
                    f"through the direction bit sign y[18] and as ysh=y>>>{sig} (bits>={sig}) "
                    f"feeding the x update; bit {k} < {sig} unread")
        return (f"vectoring mode: y12 is not an output field of {mode}; stage {b} reads y "
                f"through the direction bit sign y[18] and as ysh=y>>>{sig} feeding the x "
                f"update; bit {k} unread")
    if fld == "x" and dead:
        if k < sig:
            return (f"x12 is not an output field of {mode}; stage {b} reads x only as xsh=x>>>{sig} "
                    f"for the y update (bits>={sig}); xf passthrough is a dead end; "
                    f"bit {k} < {sig} unread")
        return (f"x12 is not an output field of {mode}; stage {b} reads x only as xsh=x>>>{sig} "
                f"for the y update; xf passthrough is a dead end; bit {k} unread")
    if fld == "y" and dead:
        if k < sig:
            return (f"y12 is not an output field of {mode}; stage {b} reads y only as ysh=y>>>{sig} "
                    f"for the x update (bits>={sig}); bit {k} < {sig} unread")
        return (f"y12 is not an output field of {mode}; stage {b} reads y only as ysh=y>>>{sig} "
                f"for the x update; bit {k} unread")
    if fld == "z" and dead:
        return (f"z12 is not an output field of {mode}; bit {k} unread beyond the direction sign bit")
    return None

# ---------- main ----------

def main():
    qdir, refdir, srcdir, outdir = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
    os.makedirs(outdir, exist_ok=True)
    rows, summary, unmap_rows, checks = [], [], [], []
    cr_kept = {}

    for mode in MODES:
        kept, unmapped = parse_seq(f"{qdir}/{mode}/seq.tsv")
        pins = parse_pins(f"{qdir}/{mode}/pins.tsv")
        ff = parse_impl_ff(f"{refdir}/U_{mode}_impl_hier.rpt")
        merge, const0cells = parse_log(f"{refdir}/U_{mode}_ooc.log")
        kept_b0_cells = {cell for (bb, fl, kk), cell in kept.items() if bb == 0}

        for name, refn in unmapped:
            unmap_rows.append(f"{mode}\t{name}\t{refn}")

        # count checks
        cnt = defaultdict(int)
        nonvoted = []
        for (b, fld, k), cell in sorted(kept.items()):
            if fld in voted_fields(mode, b):
                cnt[b] += 1
            else:
                nonvoted.append((b, fld, k, cell))
        if nonvoted:
            stop(f"{mode}: kept bits in NON-VOTED fields: {nonvoted}")
        for b in range(13):
            ffref = ff.get("(u_dut)") if b == 0 else ff.get(f"g_st[{b-1}].u_st")
            ok = cnt[b] == ffref
            checks.append(f"{mode}\tb{b}\tkept={cnt[b]}\tff={ffref}\t{'OK' if ok else 'MISMATCH'}")
            if not ok:
                stop(f"{mode} boundary {b}: kept {cnt[b]} != FF {ffref}")

        # ---- pass 1: netlist ----
        undec = []
        for b in range(13):
            for fld in voted_fields(mode, b):
                for k in range(WIDTH[fld]):
                    if (b, fld, k) in kept:
                        rows.append([mode, b, fld, k, "keep", "-", "-", "-", "net",
                                     f"seq:{kept[(b,fld,k)]}"])
                        if mode == "CR":
                            cr_kept.setdefault(b, set()).add((fld, k))
                        continue
                    pin = consumer_pin(b, fld, k)
                    info = pins.get(pin)
                    ev = (f"pin:{pin} net:{info['net']} drv:{info['drv_cell']}({info['drv_ref']}) "
                          f"loads:{info['nloads']}") if info else f"pin:{pin} not queried"
                    verdict = None
                    if info is not None and info["net"] not in ("PIN_MISSING", "PIN_NO_NET"):
                        if info["nloads"] == 0:
                            verdict = ["unread", "-", "-", "-", "net", ev]
                        elif info["drv_ref"] == "GND":
                            verdict = ["const0", "0", "-", "-", "net", ev]
                        elif info["drv_ref"] == "VCC":
                            verdict = ["const1", "1", "-", "-", "net", ev]
                        elif info["drv_ref"].startswith("FD"):
                            tgt = cell_to_bit(info["drv_cell"])
                            if tgt is None:
                                stop(f"{mode} b{b} {fld}[{k}]: alias target unmappable {info['drv_cell']}")
                            else:
                                tb, tf, tk = tgt
                                if b >= 1:
                                    stop(f"{mode} b{b} {fld}[{k}]: alias (merged bit) at boundary "
                                         f">= 1 — card section 0 stop condition")
                                if tb != b:
                                    stop(f"{mode} b{b} {fld}[{k}]: alias target on different boundary {tb}")
                                if (tb, tf, tk) not in kept:
                                    stop(f"{mode} b{b} {fld}[{k}]: alias target {tf}[{tk}] not kept")
                                verdict = ["alias", "-", tf, tk, "net", ev]
                    if verdict is None:
                        undec.append((b, fld, k))
                    else:
                        rows.append([mode, b, fld, k] + verdict)

        # ---- pass 2: synthesis log, boundary 0 only ----
        still = []
        for (b, fld, k) in undec:
            if b != 0:
                still.append((b, fld, k))
                continue
            r = log_chain(merge, const0cells, bit_to_b0cell(fld, k), kept_b0_cells)
            if r is None:
                still.append((b, fld, k))
                continue
            if r[0] == "const0":
                rows.append([mode, b, fld, k, "const0", "0", "-", "-", "log",
                             f"ooc.log merge chain {r[1]}"])
            else:
                _, (tb, tf, tk), chain = r
                rows.append([mode, b, fld, k, "alias", "-", tf, tk, "log",
                             f"ooc.log merge chain {chain}"])
        undec = still

        # ---- pass 3: model ----
        if undec:
            vecs = load_vectors(srcdir, mode)
            bdata = boundaries(mode, vecs)
            cscan = const_scan(mode, bdata, undec)
            for (b, fld, k) in undec:
                c = cscan[(b, fld, k)]
                if c is not None:
                    rows.append([mode, b, fld, k, f"const{c}", str(c), "-", "-", "model",
                                 f"model: bit constant {c} over all {len(vecs)} input vectors "
                                 f"(netlist pin dangling); origin: {const_origin(mode, b, fld, k, c)}"])
                else:
                    if sensitivity(mode, bdata, b, fld, k):
                        reason = unread_reason(mode, b, fld, k)
                        if reason is None:
                            stop(f"{mode} b{b} {fld}[{k}]: unread confirmed by sensitivity "
                                 f"but no structural reason template")
                        rows.append([mode, b, fld, k, "unread", "-", "-", "-", "model",
                                     f"pin dangling; sensitivity: flipping bit never changes output "
                                     f"words over all {len(vecs)} vectors; RTL: {reason}"])
                    else:
                        stop(f"{mode} b{b} {fld}[{k}]: non-constant, pin dangling, but flipping "
                             f"the bit CHANGES outputs - cannot classify")

        # ---- consistency at boundary 0: net vs log verdicts ----
        for r in rows:
            if r[0] != mode or r[1] != 0 or r[4] == "keep":
                continue
            # both-method rows: recompute log verdict for comparison when net verdict exists
            if r[8] == "net":
                lr = log_chain(merge, const0cells, bit_to_b0cell(r[2], r[3]), kept_b0_cells)
                if lr is None:
                    continue
                logv = "const0" if lr[0] == "const0" else f"alias:{lr[1][1]}[{lr[1][2]}]"
                netv = r[4] if r[4] != "alias" else f"alias:{r[6]}[{r[7]}]"
                dn_net = "0" if netv in ("const0", "unread") else netv
                dn_log = "0" if logv == "const0" else logv
                if dn_net != dn_log:
                    stop(f"{mode} b0 {r[2]}[{r[3]}]: net={netv} vs log={logv} inconsistent")

        # ---- merged-bit set vs card table (all boundaries) ----
        late = [(r[1], r[2], r[3]) for r in rows
                if r[0] == mode and r[4] == "alias" and int(r[1]) >= 1]
        if late:
            stop(f"{mode}: alias bits at boundary >= 1: {late}")
        aset = {(r[2], int(r[3]), int(r[7])) for r in rows
                if r[0] == mode and r[4] == "alias"}
        if aset != CARD_ALIAS[mode]:
            stop(f"{mode}: non-const merged-bit set {sorted(aset)} != card table {sorted(CARD_ALIAS[mode])}")

    # ---- CR vs Tc2 ----
    tc2 = {}
    tc2[1] = ({("x", k) for k in range(19) if k not in (8, 17)} |
              {("y", k) for k in range(19)} | {("z", k) for k in range(18)} |
              {("neg", 0), ("v", 0)})
    tc2[11] = ({("x", k) for k in range(11, 19)} | {("y", k) for k in range(19)} |
               {("z", 17), ("neg", 0), ("v", 0)})
    tc2[12] = {("y", k) for k in range(4, 19)} | {("neg", 0), ("v", 0)}
    full = {"x": range(19), "y": range(19), "z": range(18), "neg": range(1), "v": range(1)}
    for b in list(range(0, 1)) + list(range(2, 11)):
        tc2[b] = {(f, k) for f in voted_fields("CR", b) for k in full[f]}
    tc2[0] = {("z", k) for k in range(18)} | {("neg", 0), ("v", 0)}
    diff_lines = []
    for b in range(13):
        got = cr_kept.get(b, set())
        missing = sorted(tc2[b] - got)
        extra = sorted(got - tc2[b])
        diff_lines.append(f"boundary {b}: kept={len(got)} tc2={len(tc2[b])} "
                          f"missing_vs_tc2={missing if missing else '-'} "
                          f"extra_vs_tc2={extra if extra else '-'}")
        if b in (11, 12) and (missing or extra):
            stop(f"CR boundary {b}: kept set != Tc2 (missing={missing} extra={extra})")

    # ---- outputs ----
    with open(f"{outdir}/trim_table.tsv", "w") as f:
        f.write("mode\tboundary\tfield\tbit\tstatus\tconst\talias_field\talias_bit\tmethod\tevidence\n")
        for r in rows:
            f.write("\t".join(str(x) for x in r) + "\n")
    with open(f"{outdir}/trim_summary.tsv", "w") as f:
        f.write("mode\tboundary\tkept\tff_u\tconst0\tconst1\tunread\talias\n")
        for mode in MODES:
            for b in range(13):
                kk = sum(1 for r in rows if r[0] == mode and r[1] == b and r[4] == "keep")
                ffu = parse_impl_ff(f"{refdir}/U_{mode}_impl_hier.rpt")
                ffref = ffu.get("(u_dut)") if b == 0 else ffu.get(f"g_st[{b-1}].u_st")
                c0 = sum(1 for r in rows if r[0]==mode and r[1]==b and r[4]=="const0")
                c1 = sum(1 for r in rows if r[0]==mode and r[1]==b and r[4]=="const1")
                un = sum(1 for r in rows if r[0]==mode and r[1]==b and r[4]=="unread")
                al = sum(1 for r in rows if r[0]==mode and r[1]==b and r[4]=="alias")
                f.write(f"{mode}\t{b}\t{kk}\t{ffref}\t{c0}\t{c1}\t{un}\t{al}\n")
    with open(f"{outdir}/cr_vs_tc2.txt", "w") as f:
        f.write("CR kept-bit sets vs Tc2 retained sets (per boundary)\n")
        f.write("Tc2: b1 = x except bits 8,17 plus y,z,neg,v; b11/b12 per card section 0; "
                "other boundaries untrimmed.\n\n")
        f.write("\n".join(diff_lines) + "\n")
    with open(f"{outdir}/unmapped_cells.tsv", "w") as f:
        f.write("mode\tcell\tref\n")
        for r in unmap_rows:
            f.write("\t".join(r) + "\n")
    with open(f"{outdir}/undecided.tsv", "w") as f:
        f.write("mode\tboundary\tfield\tbit\treason\tpin\n")
    with open(f"{outdir}/checks.txt", "w") as f:
        f.write("\n".join(checks) + "\n")
        f.write("\nSTOP CONDITIONS:\n" + ("\n".join(STOPS) if STOPS else "none") + "\n")

    nst = len(STOPS)
    print(f"rows={len(rows)} stops={nst}")
    for s in STOPS:
        print("STOP:", s)
    sys.exit(2 if STOPS else 0)

if __name__ == "__main__":
    main()

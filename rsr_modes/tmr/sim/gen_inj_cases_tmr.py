#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
gen_inj_cases_tmr.py -- injection case-table generator + visibility precheck
for task 20261206-lab-rsr-modes-tmr (card campaigns/20261206-lab-rsr-modes-tmr/task/TASK.md
section 4.2).  Three subcommands:

  cases     emit the draft case table (formula stuck values, no flips) -> inj_cases_draft.tsv
  precheck  run the visibility precheck with the bit-exact Python model
            (rsr_modes/model/rsr_modes_ref.py) over the first NVEC=4096 IN vectors
            of each mode -> precheck_out.tsv  (evidence layer: Python 位精确模型)
  final     read precheck_out.tsv, apply stuck-value flips, emit the final
            inj_cases_tmr.tsv and the SystemVerilog include inj_rows.svh used by
            tb_tmr_inj.sv.

Case rules (card 4.2, F(b) = voted fields at boundary b in card-3.2 table order):
  S : j = 0..11, domain d = j mod 3, stage-j output register (boundary j+1),
      field = F(j+1)[j mod |F(j+1)|], field MSB, stuck = 1 if j even else 0.
  Z : domain 0 R[0], every field of F(0) one row, MSB, stuck = 1.
  V : domain 1 boundary-6 voter output, x MSB stuck = 1; CR adds neg stuck = 1.
  N : shared output register o_q0 bit 0 stuck = 1 (must be WRONG).

Visibility precheck: for every S/Z/V row, count how many of the 4096 IN vectors
have the selected bit != stuck value.  If zero, flip the stuck value and mark
"卡住值已取反".  v is modelled as 1 on every vector slot (every real vector carries
v=1 through the pipeline); neg is the preprocess flag f (constant per vector).
"""
import sys, os

HERE = os.path.dirname(os.path.abspath(__file__))
SRC  = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
VEC  = os.path.join(SRC, "rsr_modes", "sim", "vectors_modes")
sys.path.insert(0, os.path.join(SRC, "rsr_modes", "model"))
import rsr_modes_ref as REF  # noqa: E402

MODES = ["CR", "CV", "LR", "LV", "HR", "HV"]
NVEC  = 4096
FW    = {"x": 19, "y": 19, "z": 18, "neg": 1, "v": 1}

# Card 3.2 voting-field tables (order = F(b) index order).
F_B0 = {"CR": ["z", "neg", "v"], "CV": ["x", "y", "v"], "LR": ["x", "y", "z", "v"],
        "LV": ["x", "y", "v"], "HR": ["z", "v"],     "HV": ["x", "y", "v"]}
F_B12 = {"CR": ["y", "neg", "v"], "CV": ["x", "z", "v"], "LR": ["y", "v"],
         "LV": ["z", "v"],     "HR": ["x", "y", "v"], "HV": ["x", "z", "v"]}
F_MID_CR = ["x", "y", "z", "neg", "v"]
F_MID_NC = ["x", "y", "z", "v"]

def fields_at(mode, b):
    if b == 0:
        return F_B0[mode]
    if b == 12:
        return F_B12[mode]
    return F_MID_CR if mode == "CR" else F_MID_NC

def gen_rows(mode):
    """Return the ordered row list for one mode (S rows, Z rows, V rows, N row)."""
    rows = []
    for j in range(12):
        d = j % 3
        b = j + 1
        fs = fields_at(mode, b)
        f = fs[j % len(fs)]
        rows.append(dict(cls="S", dom=d, stage=j, boundary=b, field=f,
                         bit=FW[f] - 1, stuck=1 if (j % 2 == 0) else 0,
                         target="stage%d.q_%s" % (j, f)))
    for k, f in enumerate(fields_at(mode, 0)):
        rows.append(dict(cls="Z", dom=0, r0idx=k, boundary=0, field=f,
                         bit=FW[f] - 1, stuck=1,
                         target="r0.%s" % f))
    rows.append(dict(cls="V", dom=1, boundary=6, field="x", bit=18, stuck=1,
                     target="vot6.x_msb"))
    if mode == "CR":
        rows.append(dict(cls="V", dom=1, boundary=6, field="neg", bit=0, stuck=1,
                         target="vot6.neg"))
    rows.append(dict(cls="N", dom=-1, boundary=-1, field="o_q0", bit=0, stuck=1,
                     target="q0_r.bit0"))
    return rows

# ---------------------------------------------------------------- model ------
def boundary_bits(mode, vecs):
    """For each vector return dict boundary -> (xneg, yneg, zneg, f).  x/y are 19-bit
    signed (MSB = sign), z is 18-bit signed; neg = preprocess flag f; v = 1 always."""
    md = REF.MODES[mode]
    out = []
    for (xc, yc, zc) in vecs:
        x, y, z, f = REF.preprocess(mode, (xc, yc, zc))
        bb = {0: (x < 0, y < 0, z < 0, f)}
        for k in range(1, 13):
            x, y, z = REF.stage_op(md, x, y, z, k - 1)
            bb[k] = (x < 0, y < 0, z < 0, f)
        out.append(bb)
    return out

def field_bit(bb_entry, field):
    if field == "x":
        return bb_entry[0]
    if field == "y":
        return bb_entry[1]
    if field == "z":
        return bb_entry[2]
    if field == "neg":
        return bb_entry[3]
    if field == "v":
        return 1            # every real vector carries v = 1 at every boundary
    raise ValueError(field)

def load_in(mode, n=NVEC):
    vecs = []
    with open(os.path.join(VEC, "%s_in.txt" % mode)) as fh:
        for i, line in enumerate(fh):
            if i >= n:
                break
            p = line.split()
            if p:
                vecs.append((int(p[0], 16) & 0xFFF, int(p[1], 16) & 0xFFF,
                             int(p[2], 16) & 0xFFF))
    assert len(vecs) == n, (mode, len(vecs))
    return vecs

def precheck_mode(mode):
    """Return list of dicts: per row -> n_diff with original stuck, flip decision."""
    vecs = load_in(mode)
    bb = boundary_bits(mode, vecs)
    res = []
    for idx, r in enumerate(gen_rows(mode)):
        if r["cls"] == "N":
            res.append(dict(idx=idx, **r, n_diff=-1, flipped=0, stuck_final=r["stuck"],
                            note="control"))
            continue
        b = r["boundary"]
        bits = [field_bit(e[b], r["field"]) for e in bb]
        s0 = r["stuck"]
        nd = sum(1 for bit in bits if (1 if bit else 0) != s0)
        flipped = 0
        if nd == 0:
            flipped = 1
            s0 ^= 1
            nd = sum(1 for bit in bits if (1 if bit else 0) != s0)
        res.append(dict(idx=idx, **r, n_diff=nd, flipped=flipped, stuck_final=s0,
                        note=("卡住值已取反" if flipped else "")))
    return res

# ------------------------------------------------------------- SVH emit ------
# field -> (q port, d/a port, width) inside rsr_modes_stage / R[0] / voter
STG_FLD = {"x": ("q_x", "d_x", 19), "y": ("q_y", "d_y", 19), "z": ("q_z", "d_z", 18),
           "neg": ("q_neg", "a_neg", 1), "v": ("q_v", "a_v", 1)}
R0_FLD  = {"x": ("g_r0x", "x0", "o_x", 19), "y": ("g_r0y", "y0", "o_y", 19),
           "z": ("g_r0z", "z0", "o_z", 18), "neg": ("g_r0n", "n0", "o_neg", 1),
           "v": ("g_r0v", "v0", None, 1)}          # v0 next-state = launch
VOT_GEO = {"CR": ("g_vm_cr", 58, "{x,y,z,neg,v}"), "NC": ("g_vm_nc", 57, "{x,y,z,v}")}

def hx(w, bit):
    # sized based literal, e.g. 19'h40000 -- width-safe in any expression
    return "%d'h%0*x" % (w, (w + 3) // 4, 1 << bit)

def svh_expr_stuck(nat, w, bit, stuck):
    m = hx(w, bit)
    return "(%s | %s)" % (nat, m) if stuck else "(%s & ~%s)" % (nat, m)

# Register rows (S, Z, N) use the P2B X1 form (review TMR_review_1 section 6):
#   arm   : sh = <current target value> with the selected bit stuck; force tgt = sh
#   clock : always @(posedge clk) if (ce) sh <= <natural next state> | mask (or & ~mask)
# The non-blocking update reads the pre-edge next state, so the forced register
# changes exactly at the clock edge like the real register, with one bit stuck.
# The force stays connected to sh for the whole row; posedge+#1 verifies tgt === sh.
# Natural next state: S = stage d_* / a_*, Z = u_pre.o_* (v0: launch), N = om q0 slice.
# V rows: shadow = bitwise majority of the three domains' boundary registers with
# the selected bit overwritten, continuous (always @*), unchanged from round 1.

def _reg_force(idx, tgt, nat, w, bit, stuck):
    """P2B X1 register force: posedge NBA shadow, armed with current value."""
    L = []
    L.append("        reg  [%d:0] sh;" % (w - 1))
    L.append("        always @(posedge inj_armed) if (inj_row == %d) begin" % idx)
    L.append("            sh = %s;" % svh_expr_stuck(tgt, w, bit, stuck))
    L.append("            force %s = sh;" % tgt)
    L.append("        end")
    L.append("        always @(posedge clk) if (inj_armed && inj_row == %d && ce)" % idx)
    L.append("            sh <= %s;" % svh_expr_stuck(nat, w, bit, stuck))
    L.append("        always @(inj_armed) if (!inj_armed && inj_row == %d)" % idx)
    L.append("            release %s;" % tgt)
    return L

def _vis_block(idx, fexpr, gexpr):
    """visibility gate + disagreement counter (shared by S/Z/V rows)."""
    L = []
    L.append("            if (!($isunknown({%s})) && %s === 1'b1 && %s === 1'b1 && %s === 1'b1) begin"
             % (", ".join(fexpr), gexpr[0], gexpr[1], gexpr[2]))
    L.append("                if ((%s != %s) || (%s != %s) || (%s != %s)) ne_c = ne_c + 1;"
             % (fexpr[0], fexpr[1], fexpr[0], fexpr[2], fexpr[1], fexpr[2]))
    L.append("            end")
    return L

def _verify_head(idx):
    return ("        always @(posedge clk) begin\n"
            "            #1;\n"
            "            if (inj_armed && inj_row == %d) begin" % idx)

def emit_row_sv(mode, r, idx):
    """Emit one generate block (row) for inj_rows.svh."""
    L = []
    tag = "%s row%02d %s" % (mode, idx, r["cls"])
    L.append("    // ---- %s ----" % tag)
    L.append("    begin : r%02d" % idx)
    if r["cls"] == "S":
        j, d, f = r["stage"], r["dom"], r["field"]
        qp, dp, w = STG_FLD[f]
        b = r["boundary"]                     # = j+1
        nat = "dut.gen_dom[%d].gen_st[%d].u_st.%s" % (d, j, dp)
        tgt = "dut.gen_dom[%d].gen_st[%d].u_st.%s" % (d, j, qp)
        L.extend(_reg_force(idx, tgt, nat, w, r["bit"], r["stuck_final"]))
        # field compare: all three domains' stage-j q_<f>; v gate: consumer in0_v
        fexpr = []
        gexpr = []
        for dd in range(3):
            fexpr.append("dut.gen_dom[%d].gen_st[%d].u_st.%s" % (dd, j, qp))
            if b <= 11:
                gexpr.append("dut.gen_dom[%d].gen_st[%d].u_st.in0_v" % (dd, b))
            else:
                gexpr.append("dut.gen_dom[%d].u_round.i_valid" % dd)
        L.append(_verify_head(idx))
        L.append("            if (%s === sh) fv_ok = fv_ok + 1; else fv_bad = fv_bad + 1;" % tgt)
        L.extend(_vis_block(idx, fexpr, gexpr))
        L.append("            end")
        L.append("        end")
        L.append("    end")
    elif r["cls"] == "Z":
        d, f = 0, r["field"]
        gb, reg, pre, w = R0_FLD[f]
        nat = ("dut.launch" if pre is None else "dut.gen_dom[0].u_pre.%s" % pre)
        tgt = "dut.gen_dom[0].%s.%s" % (gb, reg)
        L.extend(_reg_force(idx, tgt, nat, w, r["bit"], r["stuck_final"]))
        fexpr, gexpr = [], []
        for dd in range(3):
            fexpr.append("dut.gen_dom[%d].%s.%s" % (dd, gb, reg))
            gexpr.append("dut.gen_dom[%d].gen_st[0].u_st.in0_v" % dd)
        L.append(_verify_head(idx))
        L.append("            if (%s === sh) fv_ok = fv_ok + 1; else fv_bad = fv_bad + 1;" % tgt)
        L.extend(_vis_block(idx, fexpr, gexpr))
        L.append("            end")
        L.append("        end")
        L.append("    end")
    elif r["cls"] == "V":
        geo, w, pack = VOT_GEO["CR" if mode == "CR" else "NC"]
        f = r["field"]
        # boundary-6 stage-5 outputs -> voter-input packing per mode
        if mode == "CR":
            packs = ("{dut.gen_dom[%d].gen_st[5].u_st.q_x, dut.gen_dom[%d].gen_st[5].u_st.q_y, "
                     "dut.gen_dom[%d].gen_st[5].u_st.q_z, dut.gen_dom[%d].gen_st[5].u_st.q_neg, "
                     "dut.gen_dom[%d].gen_st[5].u_st.q_v}")
        else:
            packs = ("{dut.gen_dom[%d].gen_st[5].u_st.q_x, dut.gen_dom[%d].gen_st[5].u_st.q_y, "
                     "dut.gen_dom[%d].gen_st[5].u_st.q_z, dut.gen_dom[%d].gen_st[5].u_st.q_v}")
        b6 = [packs % (dd, dd, dd, dd, dd) if mode == "CR" else packs % (dd, dd, dd, dd)
              for dd in range(3)]
        maj = "((%s & %s) | (%s & %s) | (%s & %s))" % (b6[0], b6[1], b6[1], b6[2], b6[0], b6[2])
        # stuck bit position inside the voter bus: x MSB = bus MSB; neg = bit 1
        bitpos = (w - 1) if f == "x" else 1
        mask = hx(w, bitpos)
        shv = "(v6_maj | %s)" % mask if r["stuck_final"] else "(v6_maj & ~%s)" % mask
        vot = "dut.gen_dom[1].gen_votm[6].%s.u_vot.maj" % geo
        stg_in = ("in0_x" if f == "x" else "in0_neg")
        # x slice of the voter bus seen by stage 6: CR [57:39], NC [56:38]; neg = bit 1
        if f == "x":
            sl = "[%d:%d]" % (w - 1, w - 19)
        else:
            sl = "[1]"
        L.append("        wire [%d:0] v6_maj = %s;" % (w - 1, maj))
        L.append("        wire [%d:0] v6_sh  = %s;" % (w - 1, shv))
        # card 3.4: V shadow is a continuous function of the three domains'
        # boundary registers (always @* / continuous assign); the force
        # re-applies whenever the shadow moves, so the forced port equals the
        # shadow at every instant.
        L.append("        always @* if (inj_armed && inj_row == %d) begin" % idx)
        L.append("            if (inj_fb) begin")
        L.append("                force dut.gen_dom[1].gen_st[6].u_st.%s = v6_sh%s;" % (stg_in, sl))
        L.append("            end else begin")
        L.append("                force %s = v6_sh;" % vot)
        L.append("            end")
        L.append("        end")
        L.append("        always @(inj_armed) if (!inj_armed && inj_row == %d) begin" % idx)
        L.append("            release %s;" % vot)
        L.append("            release dut.gen_dom[1].gen_st[6].u_st.%s;" % stg_in)
        L.append("        end")
        # field compare: stage-6 voted inputs of the three domains
        fexpr = ["dut.gen_dom[%d].gen_st[6].u_st.%s" % (dd, stg_in) for dd in range(3)]
        gexpr = ["dut.gen_dom[%d].gen_st[6].u_st.in0_v" % dd for dd in range(3)]
        L.append(_verify_head(idx))
        L.append("            if (inj_fb) begin")
        L.append("                if (dut.gen_dom[1].gen_st[6].u_st.%s === v6_sh%s) fv_ok = fv_ok + 1;"
                 % (stg_in, sl))
        L.append("                else fv_bad = fv_bad + 1;")
        L.append("            end else begin")
        L.append("                if ((%s === v6_sh) && (dut.gen_dom[1].gen_st[6].u_st.%s === v6_sh%s))"
                 % (vot, stg_in, sl))
        L.append("                    fv_ok = fv_ok + 1;")
        L.append("                else fv_bad = fv_bad + 1;")
        L.append("            end")
        L.extend(_vis_block(idx, fexpr, gexpr))
        L.append("            end")
        L.append("        end")
        L.append("    end")
    elif r["cls"] == "N":
        # shared output register q0_r; shadow = terminal voter q0 slice, bit0 -> 1
        cw = 25 if mode in ("CV", "HR", "HV") else 13
        hi = cw - 1
        lo = cw - 12
        L.extend(_reg_force(idx, "dut.q0_r", "dut.om[%d:%d]" % (hi, lo), 12, 0, 1))
        L.append(_verify_head(idx))
        L.append("            if (dut.q0_r === sh) fv_ok = fv_ok + 1; else fv_bad = fv_bad + 1;")
        L.append("            end")
        L.append("        end")
        L.append("    end")
    return "\n".join(L) + "\n"

def emit_svh(final_rows):
    out = []
    out.append("// AUTO-GENERATED by gen_inj_cases_tmr.py -- do not edit.")
    out.append("// Per-mode injection row blocks for tb_tmr_inj.sv (included at module scope).")
    out.append("// Each row is a generate block guarded at runtime by inj_row == <idx>.")
    out.append("")
    for i, mode in enumerate(MODES):
        kw = "if" if i == 0 else "else if"
        out.append("%s (MODE == \"%s\") begin : g_inj_%s" % (kw, mode, mode))
        for idx, r in enumerate(final_rows[mode]):
            out.append(emit_row_sv(mode, r, idx).rstrip("\n"))
        out.append("end")
    out.append("")
    return "\n".join(out)

def write_cases_tsv(final_rows, path):
    cols = ["mode", "row", "class", "domain", "boundary", "field", "bit",
            "stuck_orig", "stuck_final", "flipped", "n_diff", "target", "note"]
    with open(path, "w") as fh:
        fh.write("\t".join(cols) + "\n")
        for mode in MODES:
            for idx, r in enumerate(final_rows[mode]):
                fh.write("\t".join(str(x) for x in [
                    mode, idx, r["cls"], r["dom"], r["boundary"], r["field"],
                    r["bit"], r["stuck"], r["stuck_final"], r["flipped"],
                    r["n_diff"], r["target"], r["note"]]) + "\n")

def cmd_cases():
    rows = {m: gen_rows(m) for m in MODES}
    path = os.path.join(HERE, "inj_cases_draft.tsv")
    with open(path, "w") as fh:
        fh.write("mode\trow\tclass\tdomain\tboundary\tfield\tbit\tstuck\ttarget\n")
        for m in MODES:
            for idx, r in enumerate(rows[m]):
                fh.write("\t".join(str(x) for x in [
                    m, idx, r["cls"], r["dom"], r["boundary"], r["field"],
                    r["bit"], r["stuck"], r["target"]]) + "\n")
    print("wrote %s (%d rows)" % (path, sum(len(v) for v in rows.values())))

def cmd_precheck():
    allres = {}
    for m in MODES:
        allres[m] = precheck_mode(m)
        nd = sum(1 for r in allres[m] if r["cls"] != "N" and r["n_diff"] == 0)
        fl = sum(1 for r in allres[m] if r["flipped"])
        print("%s: rows=%d flipped=%d still_invisible=%d" % (m, len(allres[m]), fl, nd))
    path = os.path.join(HERE, "precheck_out.tsv")
    cols = ["mode", "row", "class", "domain", "boundary", "field", "bit",
            "stuck_orig", "stuck_final", "flipped", "n_diff", "target", "note"]
    with open(path, "w") as fh:
        fh.write("\t".join(cols) + "\n")
        for m in MODES:
            for r in allres[m]:
                fh.write("\t".join(str(x) for x in [
                    m, r["idx"], r["cls"], r["dom"], r["boundary"], r["field"],
                    r["bit"], r["stuck"], r["stuck_final"], r["flipped"],
                    r["n_diff"], r["target"], r["note"]]) + "\n")
    print("wrote %s" % path)

def cmd_final():
    # apply flips from precheck_out.tsv
    flips = {}
    ppath = os.path.join(HERE, "precheck_out.tsv")
    with open(ppath) as fh:
        hdr = fh.readline().rstrip("\n").split("\t")
        for line in fh:
            c = line.rstrip("\n").split("\t")
            d = dict(zip(hdr, c))
            flips[(d["mode"], int(d["row"]))] = (int(d["stuck_final"]), int(d["flipped"]),
                                                 int(d["n_diff"]), d["note"])
    final_rows = {}
    for m in MODES:
        rs = []
        for idx, r in enumerate(gen_rows(m)):
            r = dict(r)
            if (m, idx) in flips:
                sf, fl, nd, note = flips[(m, idx)]
                r["stuck_final"] = sf
                r["flipped"] = fl
                r["n_diff"] = nd
                r["note"] = note
            else:
                r["stuck_final"] = r["stuck"]
                r["flipped"] = 0
                r["n_diff"] = -1
                r["note"] = ""
            rs.append(r)
        final_rows[m] = rs
    write_cases_tsv(final_rows, os.path.join(HERE, "inj_cases_tmr.tsv"))
    with open(os.path.join(HERE, "inj_rows.svh"), "w") as fh:
        fh.write(emit_svh(final_rows))
    print("wrote inj_cases_tmr.tsv + inj_rows.svh")

if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "cases"
    {"cases": cmd_cases, "precheck": cmd_precheck, "final": cmd_final}[cmd]()

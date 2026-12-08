#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
gen_inj_cases_tmrtrim.py -- TRIM=1 injection case mapping for task
20261206-lab-rsr-modes-tmrtrim (card section 3.3).  Inputs:

  inj_cases_tmr.tsv   reworked case table (committed; never modified)
  trim_table.tsv      A_fix trim table (the only trim data source)

Outputs (all committed BEFORE any injection run, per card):
  inj_cases_tmrtrim.tsv    original rows, same order, + pos / trim_status / suppl
  inj_cases_trim_suppl.tsv supplementary rows (source=trim), precheck included
  inj_rows_trim.svh        TRIM=1 row blocks for tb_tmr_inj.sv

Bit-number mapping (card 3.3): the case table stays in (field, bit) of the
full-width register image; pos is the compressed position on the voter port or
the compressed R[0] register.  Rows whose selected bit is trimmed
(status != keep): S runs as usual (outcome trimmed); Z/V are not run
(n/a-trimmed).  Every such original row gets one supplementary row: same
class/domain/boundary/field, bit = highest kept bit of that field at that
boundary; if the field has no kept bits, rotate forward in F(b) order to the
first field with kept bits and take its highest kept bit.  stuck rule and
visibility precheck are the same as for the original rows.
"""
import sys, os

HERE = os.path.dirname(os.path.abspath(__file__))
SRC  = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
VEC  = os.path.join(SRC, "rsr_modes", "sim", "vectors_modes")
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(SRC, "rsr_modes", "model"))
import rsr_modes_ref as REF              # noqa: E402
import gen_inj_cases_tmr as G            # noqa: E402  (reuse S/N row emitters)

MODES = G.MODES
FW    = {"x": 19, "y": 19, "z": 18, "neg": 1, "v": 1}

# ------------------------------------------------------------ trim table ----
def load_trim(tab):
    st = {}
    with open(tab) as fh:
        next(fh)
        for line in fh:
            c = line.rstrip("\n").split("\t")
            # mode boundary field bit status const alias_field alias_bit ...
            st[(c[0], int(c[1]), c[2], int(c[3]))] = (c[4], c[5], c[6], c[7])
    return st

def pos_of(st, m, b, f, k):
    """compressed voter-word position of kept bit (f,k) at (m,b)."""
    cnt = 0
    for ff in ("x", "y", "z"):
        for kk in range(FW[ff]):
            row = st.get((m, b, ff, kk))
            if row is not None and row[0] == "keep":
                if ff == f and kk == k:
                    return cnt
                cnt += 1
    if f == "neg":
        return cnt
    if f == "v":
        return cnt + nvoted(st, m, b)
    raise KeyError((m, b, f, k))

def kept_bits(st, m, b, f):
    return [k for k in range(FW[f])
            if st.get((m, b, f, k)) is not None and st[(m, b, f, k)][0] == "keep"]

def nvoted(st, m, b):
    """1 if neg is voted at (m,b) (it is in the voted-field table)."""
    return 1 if st.get((m, b, "neg", 0)) is not None else 0

def voter_width(st, m, b):
    n = 0
    for ff in ("x", "y", "z"):
        n += len(kept_bits(st, m, b, ff))
    n += nvoted(st, m, b)          # neg
    n += 1                          # v
    return n

def neg_pos(st, m, b):
    n = 0
    for ff in ("x", "y", "z"):
        n += len(kept_bits(st, m, b, ff))
    return n

def v_pos(st, m, b):
    return neg_pos(st, m, b) + nvoted(st, m, b)

# ------------------------------------------------------- case table load ----
def load_cases():
    rows = {}
    hdr = None
    with open(os.path.join(HERE, "inj_cases_tmr.tsv")) as fh:
        hdr = fh.readline().rstrip("\n").split("\t")
        for line in fh:
            c = line.rstrip("\n").split("\t")
            d = dict(zip(hdr, c))
            d["cls"] = d["class"]
            d["row"] = int(d["row"]); d["boundary"] = int(d["boundary"])
            d["bit"] = int(d["bit"]); d["n_diff"] = int(d["n_diff"])
            d["stuck_orig"] = int(d["stuck_orig"]); d["stuck_final"] = int(d["stuck_final"])
            d["flipped"] = int(d["flipped"]); d["domain"] = int(d["domain"])
            rows.setdefault(d["mode"], []).append(d)
    return rows

# ---------------------------------------------------------- precheck --------
def load_in(mode, n=4096):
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

def boundary_vals(mode, vecs):
    """full-width x,y,z (+neg flag) per boundary per vector."""
    md = REF.MODES[mode]
    out = []
    for (xc, yc, zc) in vecs:
        x, y, z, f = REF.preprocess(mode, (xc, yc, zc))
        bb = {0: (x, y, z, f)}
        for k in range(1, 13):
            x, y, z = REF.stage_op(md, x, y, z, k - 1)
            bb[k] = (x, y, z, f)
        out.append(bb)
    return out

def field_val(entry, field):
    if field == "x":  return entry[0]
    if field == "y":  return entry[1]
    if field == "z":  return entry[2]
    if field == "neg": return 1 if entry[3] else 0
    if field == "v":  return 1
    raise ValueError(field)

# ------------------------------------------------------------- SV emit ------
def hx(w, bit):
    return "%d'h%0*x" % (w, (w + 3) // 4, 1 << bit)

def stuck_expr(nat, w, pos, stuck):
    m = hx(w, pos)
    return "(%s | %s)" % (nat, m) if stuck else "(%s & ~%s)" % (nat, m)

def exp_concat(st, m, b, f, vm):
    """concat literal expanding compressed voter word vm into field f bits
    [FW-1:0]: kept bit k -> vm[pos]; alias -> vm[target pos]; const/unread ->
    constant.  Non-voted fields keep zero."""
    W = FW[f]
    parts = []
    for k in range(W - 1, -1, -1):
        row = st.get((m, b, f, k))
        if row is None:
            parts.append("1'b0")
            continue
        s, cv, af, ab = row
        if s == "keep":
            parts.append("%s[%d]" % (vm, pos_of(st, m, b, f, k)))
        elif s == "alias":
            parts.append("%s[%d]" % (vm, pos_of(st, m, b, af, int(ab))))
        elif s == "const1":
            parts.append("1'b1")
        else:
            parts.append("1'b0")
    return "{%s}" % ", ".join(parts)

def r0nat_concat(st, m):
    """compressed R[0] natural next-state of domain 0, pack order reversed for
    concatenation (MSB first)."""
    parts = []
    ent = []
    for ff in ("x", "y", "z"):
        for kk in range(FW[ff]):
            row = st.get((m, 0, ff, kk))
            if row is not None and row[0] == "keep":
                ent.append("dut.gen_dom[0].u_pre.o_%s[%d]" % (ff, kk))
    if nvoted(st, m, 0):
        ent.append("dut.gen_dom[0].u_pre.o_neg")
    ent.append("dut.launch")
    ent.reverse()           # concat is MSB first; pack order is ascending
    return "{%s}" % ", ".join(ent)

def emit_s_row(mode, r, idx):
    rr = dict(cls="S", dom=r["domain"], stage=r["boundary"] - 1,
              boundary=r["boundary"], field=r["field"], bit=r["bit"],
              stuck_final=r["stuck_final"])
    return G.emit_row_sv(mode, rr, idx)

def emit_n_row(mode, idx):
    rr = dict(cls="N")
    return G.emit_row_sv(mode, rr, idx)

def emit_z_row_trim(st, mode, r, idx):
    f = r["field"]; bit = r["bit"]; stuck = r["stuck_final"]
    W0 = voter_width(st, mode, 0)
    ppos = pos_of(st, mode, 0, f, bit)
    tgt = "dut.gen_dom[0].g_r0t.r0c"
    L = []
    L.append("    begin : r%02d" % idx)
    L.append("        reg  [%d:0] sh;" % (W0 - 1))
    L.append("        wire [%d:0] r0nat = %s;" % (W0 - 1, r0nat_concat(st, mode)))
    L.append("        always @(posedge inj_armed) if (inj_row == %d) begin" % idx)
    L.append("            sh = %s;" % stuck_expr(tgt, W0, ppos, stuck))
    L.append("            force %s = sh;" % tgt)
    L.append("        end")
    L.append("        always @(posedge clk) if (inj_armed && inj_row == %d && ce)" % idx)
    L.append("            sh <= %s;" % stuck_expr("r0nat", W0, ppos, stuck))
    L.append("        always @(inj_armed) if (!inj_armed && inj_row == %d)" % idx)
    L.append("            release %s;" % tgt)
    # verify + visibility: compressed R[0] images of the three domains differ
    # exactly in the injected bit, so counting them is the same count as the
    # full-width field registers (card 3.3 ne口径).
    fexpr = ["dut.gen_dom[%d].g_r0t.r0c" % dd for dd in range(3)]
    gexpr = ["dut.gen_dom[%d].gen_st[0].u_st.in0_v" % dd for dd in range(3)]
    L.append("        always @(posedge clk) begin")
    L.append("            #1;")
    L.append("            if (inj_armed && inj_row == %d) begin" % idx)
    L.append("            if (%s === sh) fv_ok = fv_ok + 1; else fv_bad = fv_bad + 1;" % tgt)
    L.append("            if (!($isunknown({%s})) && %s === 1'b1 && %s === 1'b1 && %s === 1'b1) begin"
             % (", ".join(fexpr), gexpr[0], gexpr[1], gexpr[2]))
    L.append("                if ((%s != %s) || (%s != %s) || (%s != %s)) ne_c = ne_c + 1;"
             % (fexpr[0], fexpr[1], fexpr[0], fexpr[2], fexpr[1], fexpr[2]))
    L.append("            end")
    L.append("            end")
    L.append("        end")
    L.append("    end")
    return "\n".join(L) + "\n"

def emit_v_row_trim(st, mode, r, idx):
    f = r["field"]; stuck = r["stuck_final"]
    b = 6
    WB = voter_width(st, mode, b)
    vot = "dut.gen_dom[1].gen_votm[6].g_vmt.u_vot.maj"
    pa = "dut.gen_dom[1].gen_votm[6].g_vmt.pa"
    pb = "dut.gen_dom[1].gen_votm[6].g_vmt.pb"
    pc = "dut.gen_dom[1].gen_votm[6].g_vmt.pc"
    maj = "((%s & %s) | (%s & %s) | (%s & %s))" % (pa, pb, pb, pc, pa, pc)
    if f == "x":
        bitpos = pos_of(st, mode, b, "x", 18)
    else:                       # neg
        bitpos = neg_pos(st, mode, b)
    mask = hx(WB, bitpos)
    shv = "(v6_maj | %s)" % mask if stuck else "(v6_maj & ~%s)" % mask
    stg_in = "in0_x" if f == "x" else "in0_neg"
    # expanded comparison value: compressed shadow expanded back per trim table
    if f == "x":
        expc = exp_concat(st, mode, b, "x", "v6_sh")
        cmpexpr = "%s === %s" % ("dut.gen_dom[1].gen_st[6].u_st.in0_x", expc)
    else:
        cmpexpr = "%s === v6_sh[%d]" % ("dut.gen_dom[1].gen_st[6].u_st.in0_neg",
                                        neg_pos(st, mode, b))
    L = []
    L.append("    begin : r%02d" % idx)
    L.append("        wire [%d:0] v6_maj = %s;" % (WB - 1, maj))
    L.append("        wire [%d:0] v6_sh  = %s;" % (WB - 1, shv))
    L.append("        always @* if (inj_armed && inj_row == %d) begin" % idx)
    L.append("            if (inj_fb) begin")
    if f == "x":
        L.append("                force dut.gen_dom[1].gen_st[6].u_st.in0_x = %s;"
                 % exp_concat(st, mode, b, "x", "v6_sh"))
    else:
        L.append("                force dut.gen_dom[1].gen_st[6].u_st.in0_neg = v6_sh[%d];"
                 % neg_pos(st, mode, b))
    L.append("            end else begin")
    L.append("                force %s = v6_sh;" % vot)
    L.append("            end")
    L.append("        end")
    L.append("        always @(inj_armed) if (!inj_armed && inj_row == %d) begin" % idx)
    L.append("            release %s;" % vot)
    L.append("            release dut.gen_dom[1].gen_st[6].u_st.%s;" % stg_in)
    L.append("        end")
    fexpr = ["dut.gen_dom[%d].gen_st[6].u_st.%s" % (dd, stg_in) for dd in range(3)]
    gexpr = ["dut.gen_dom[%d].gen_st[6].u_st.in0_v" % dd for dd in range(3)]
    L.append("        always @(posedge clk) begin")
    L.append("            #1;")
    L.append("            if (inj_armed && inj_row == %d) begin" % idx)
    L.append("            if (inj_fb) begin")
    L.append("                if (%s) fv_ok = fv_ok + 1; else fv_bad = fv_bad + 1;" % cmpexpr)
    L.append("            end else begin")
    L.append("                if ((%s === v6_sh) && %s) fv_ok = fv_ok + 1; else fv_bad = fv_bad + 1;"
             % (vot, cmpexpr))
    L.append("            end")
    L.append("            if (!($isunknown({%s})) && %s === 1'b1 && %s === 1'b1 && %s === 1'b1) begin"
             % (", ".join(fexpr), gexpr[0], gexpr[1], gexpr[2]))
    L.append("                if ((%s != %s) || (%s != %s) || (%s != %s)) ne_c = ne_c + 1;"
             % (fexpr[0], fexpr[1], fexpr[0], fexpr[2], fexpr[1], fexpr[2]))
    L.append("            end")
    L.append("            end")
    L.append("        end")
    L.append("    end")
    return "\n".join(L) + "\n"

# ------------------------------------------------------------- driver -------
def main():
    tab = sys.argv[1] if len(sys.argv) > 1 else \
        os.path.join(SRC, "..", "results", "A_fix", "trim", "trim_table.tsv")
    if not os.path.exists(tab):
        tab = os.path.join(HERE, "trim_table_A_fix.tsv")
    st = load_trim(tab)
    cases = load_cases()

    # ---- annotate original rows with pos/trim_status, find supplementary rows
    suppl = {}          # mode -> list of supplementary row dicts
    ann = {}            # mode -> annotated original rows
    for m in MODES:
        suppl[m] = []
        ann[m] = []
        for r in cases[m]:
            r = dict(r)
            cls = r["cls"]
            if cls == "N":
                r["pos"] = -1; r["trim_status"] = "control"; r["run_t1"] = 1
                ann[m].append(r); continue
            row = st.get((m, r["boundary"], r["field"], r["bit"]))
            s = row[0] if row else "novote"
            r["trim_status"] = s
            if s == "keep":
                r["pos"] = pos_of(st, m, r["boundary"], r["field"], r["bit"])
                r["run_t1"] = 1
            else:
                r["pos"] = -1
                r["run_t1"] = 1 if cls == "S" else 0     # Z/V trimmed: not run
                # supplementary row (source=trim)
                flds = G.fields_at(m, r["boundary"])
                fi = flds.index(r["field"])
                sf, sb = None, None
                for off in range(len(flds)):
                    cand = flds[(fi + off) % len(flds)]
                    kb = kept_bits(st, m, r["boundary"], cand)
                    if kb:
                        sf, sb = cand, max(kb)
                        break
                assert sf is not None, (m, r)
                suppl[m].append(dict(
                    cls=cls, domain=r["domain"], boundary=r["boundary"],
                    field=sf, bit=sb, stuck_orig=r["stuck_orig"],
                    src_row=r["row"], pos=pos_of(st, m, r["boundary"], sf, sb),
                    stage=r["boundary"] - 1))
            ann[m].append(r)

    # ---- precheck supplementary rows (bit-exact model)
    supfinal = {}
    for m in MODES:
        supfinal[m] = []
        if not suppl[m]:
            continue
        vecs = load_in(m)
        bb = boundary_vals(m, vecs)
        for srow in suppl[m]:
            b = srow["boundary"]
            bits = [ (field_val(e[b], srow["field"]) >> srow["bit"]) & 1 for e in bb ]
            s0 = srow["stuck_orig"]
            nd = sum(1 for bit in bits if bit != s0)
            fl = 0
            if nd == 0:
                fl = 1; s0 ^= 1
                nd = sum(1 for bit in bits if bit != s0)
            srow = dict(srow)
            srow["stuck_final"] = s0; srow["flipped"] = fl; srow["n_diff"] = nd
            srow["note"] = "卡住值已取反" if fl else ""
            supfinal[m].append(srow)
            print("suppl %s src_row=%d %s[%d] stuck=%d flip=%d n_diff=%d"
                  % (m, srow["src_row"], srow["field"], srow["bit"], s0, fl, nd))

    # ---- write inj_cases_tmrtrim.tsv (original rows, same order)
    cols = ["mode", "row", "class", "domain", "boundary", "field", "bit",
            "stuck_orig", "stuck_final", "flipped", "n_diff", "target",
            "pos", "trim_status", "suppl", "note"]
    with open(os.path.join(HERE, "inj_cases_tmrtrim.tsv"), "w") as fh:
        fh.write("\t".join(cols) + "\n")
        for m in MODES:
            for r in ann[m]:
                sup = 1 if any(s["src_row"] == r["row"] for s in suppl[m]) else 0
                fh.write("\t".join(str(x) for x in [
                    m, r["row"], r["cls"], r["domain"], r["boundary"], r["field"],
                    r["bit"], r["stuck_orig"], r["stuck_final"], r["flipped"],
                    r["n_diff"], r["target"], r["pos"], r["trim_status"], sup,
                    r["note"]]) + "\n")

    # ---- write inj_cases_trim_suppl.tsv; supplementary row indices continue
    # after the original rows of the same mode
    scols = ["mode", "row", "src_row", "class", "domain", "boundary", "field",
             "bit", "pos", "stuck_orig", "stuck_final", "flipped", "n_diff",
             "source", "note"]
    with open(os.path.join(HERE, "inj_cases_trim_suppl.tsv"), "w") as fh:
        fh.write("\t".join(scols) + "\n")
        for m in MODES:
            base = len(cases[m])
            for i, srow in enumerate(supfinal[m]):
                fh.write("\t".join(str(x) for x in [
                    m, base + i, srow["src_row"], srow["cls"], srow["domain"],
                    srow["boundary"], srow["field"], srow["bit"], srow["pos"],
                    srow["stuck_orig"], srow["stuck_final"], srow["flipped"],
                    srow["n_diff"], "trim", srow["note"]]) + "\n")

    # ---- emit inj_rows_trim.svh
    out = []
    out.append("// AUTO-GENERATED by gen_inj_cases_tmrtrim.py -- do not edit.")
    out.append("// TRIM=1 injection row blocks for tb_tmr_inj.sv (included at module")
    out.append("// scope inside the TRIM==1 generate branch).  S/N rows are identical")
    out.append("// to TRIM=0; Z rows force the compressed R[0] register g_r0t.r0c;")
    out.append("// V rows force the compressed voter output g_vmt.u_vot.maj.")
    out.append("")
    for i, m in enumerate(MODES):
        kw = "if" if i == 0 else "else if"
        out.append('%s (MODE == "%s") begin : g_injT_%s' % (kw, m, m))
        base = len(cases[m])
        for r in ann[m]:
            idx = r["row"]
            if r["cls"] == "N":
                out.append(emit_n_row(m, idx).rstrip("\n"))
            elif r["cls"] == "S":
                out.append(emit_s_row(m, r, idx).rstrip("\n"))
            elif r["cls"] == "Z" and r["run_t1"]:
                out.append("    // ---- %s row%02d Z ----" % (m, idx))
                out.append(emit_z_row_trim(st, m, r, idx).rstrip("\n"))
            elif r["cls"] == "V":
                out.append("    // ---- %s row%02d V ----" % (m, idx))
                out.append(emit_v_row_trim(st, m, r, idx).rstrip("\n"))
            # trimmed Z rows (run_t1==0) are not emitted: never run
        for i2, srow in enumerate(supfinal[m]):
            idx = base + i2
            if srow["cls"] == "Z":
                rr = dict(srow)
                out.append("    // ---- %s row%02d suppl-trim Z (src_row=%d) ----"
                           % (m, idx, srow["src_row"]))
                out.append(emit_z_row_trim(st, m, rr, idx).rstrip("\n"))
            elif srow["cls"] == "S":
                rr = dict(cls="S", dom=srow["domain"], stage=srow["boundary"] - 1,
                          boundary=srow["boundary"], field=srow["field"],
                          bit=srow["bit"], stuck_final=srow["stuck_final"])
                out.append("    // ---- %s row%02d suppl-trim S (src_row=%d) ----"
                           % (m, idx, srow["src_row"]))
                out.append(G.emit_row_sv(m, rr, idx).rstrip("\n"))
            elif srow["cls"] == "V":
                out.append("    // ---- %s row%02d suppl-trim V (src_row=%d) ----"
                           % (m, idx, srow["src_row"]))
                out.append(emit_v_row_trim(st, m, srow, idx).rstrip("\n"))
        out.append("end")
    out.append("")
    with open(os.path.join(HERE, "inj_rows_trim.svh"), "w") as fh:
        fh.write("\n".join(out) + "\n")
    print("wrote inj_cases_tmrtrim.tsv, inj_cases_trim_suppl.tsv, inj_rows_trim.svh")
    ntrim = sum(1 for m in MODES for r in ann[m] if r["trim_status"] not in ("keep", "control"))
    print("trimmed original rows: %d; supplementary rows: %d"
          % (ntrim, sum(len(v) for v in supfinal.values())))

if __name__ == "__main__":
    main()

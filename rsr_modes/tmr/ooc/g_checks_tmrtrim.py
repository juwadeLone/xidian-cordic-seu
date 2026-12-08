#!/usr/bin/env python3
# TMRTRIM card gate checks G1-G6 -> g_checks.tsv + g_checks.txt.
# Usage: python3 -I -B g_checks_tmrtrim.py <workdir> <outdir> <trim_summary.tsv> <ref_T_dir>
#   <ref_T_dir> holds the 6ffa9039f T-<mode>/util_{synth,impl}_hier.rpt for G3.
# Parses util_impl_hier.rpt / util_impl.rpt / timing_summary.rpt / ooc.log only.
# Evidence layer: synthesis + routed OOC reports (Vivado 2018.3, xc7k325tffg900-2).
import os
import re
import sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from mk_p4_table import parse_hier, parse_timing, MODES
from mk_p5_table import BUILDS5
from g_checks_tmr import (parse_primitives, parse_voter_module_w,
                          voter_base_module, inst_rows, self_row)

BAD_PRIM = re.compile(r"^(RAM|SRL|DSP)")

# Card section 1 table: per-mode per-stage FF (stages 0..11 = boundaries 1..12),
# counted from the U-<mode> util_impl_hier.rpt (P3).
STAGE_FF = {
    "CR": [42, 54, 58, 58, 58, 58, 58, 58, 58, 58, 30, 17],
    "CV": [39, 53, 57, 57, 57, 57, 57, 57, 57, 57, 45, 29],
    "LR": [45, 45, 45, 48, 48, 48, 47, 46, 45, 44, 28, 15],
    "LV": [35, 36, 48, 48, 48, 48, 47, 46, 45, 44, 18, 15],
    "HR": [56, 57, 57, 57, 57, 56, 56, 56, 56, 56, 40, 29],
    "HV": [55, 57, 57, 57, 57, 56, 56, 56, 56, 56, 45, 30],
}
OUT_FF = {"CR": 13, "CV": 25, "LR": 13, "LV": 13, "HR": 25, "HV": 25}


def load_kept(path):
    """trim_summary.tsv -> kept[mode][boundary] = kept width."""
    kept = {}
    with open(path, errors="replace") as f:
        hdr = f.readline().rstrip("\n").split("\t")
        idx = {c: i for i, c in enumerate(hdr)}
        for line in f:
            c = line.rstrip("\n").split("\t")
            kept.setdefault(c[idx["mode"]], {})[int(c[idx["boundary"]])] = int(c[idx["kept"]])
    return kept


def table_lines(path):
    """Instance rows of a hierarchical utilization report: '|' lines at or after
    the column-header row ('| Instance | Module | ...'), i.e. excluding the
    report header block (tool/date/host/command/design lines)."""
    out = []
    started = False
    with open(path, errors="replace") as f:
        for line in f:
            s = line.lstrip()
            if not started:
                if s.startswith("|") and "Instance" in s and "Module" in s:
                    started = True
                else:
                    continue
            if s.startswith("|"):
                out.append(line.rstrip("\n"))
            elif re.match(r"^-{3,}\s*$", s):
                continue
            elif out:
                break
    return out


def route_before_reports(logpath):
    """Check 'route_design completed successfully' precedes report generation in
    the log.  In batch -source mode the tcl commands themselves are not echoed,
    so this verifies the phrase is present; ordering is structural in the tcl
    (reports written after the second route_design)."""
    if not os.path.exists(logpath):
        return False, "no ooc.log"
    n = 0
    with open(logpath, errors="replace") as f:
        for line in f:
            if "route_design completed successfully" in line:
                n += 1
    return n >= 2, f"route_ok_count={n} (tcl order: reports after final route)"


def main():
    work, outdir, tsum_path, ref_dir = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
    os.makedirs(outdir, exist_ok=True)
    kept = load_kept(tsum_path)
    checks = []
    parsed = {}

    for bid in BUILDS5:
        d = os.path.join(work, bid)
        hier_p = os.path.join(d, "util_impl_hier.rpt")
        impl_p = os.path.join(d, "util_impl.rpt")
        tim_p = os.path.join(d, "timing_summary.rpt")
        log_p = os.path.join(d, "ooc.log")
        rows, top = parse_hier(hier_p)
        wns, whs, met = parse_timing(tim_p)
        prims = parse_primitives(impl_p) if os.path.exists(impl_p) else []
        bad_prims = [p for p in prims if BAD_PRIM.match(p)]
        vwm = parse_voter_module_w(log_p)
        mode = bid[3:]
        kernel = next((r for r in rows if r["inst"] == "u_dut"
                       and "tmr_modes" in r["mod"]), None)
        parsed[bid] = dict(rows=rows, kernel=kernel, top=top, wns=wns,
                           whs=whs, met=met, prims=prims, bad_prims=bad_prims,
                           vwm=vwm)

        # ---- G1: no LUTRAM/SRL/DSP48/RAMB* anywhere ----
        if kernel is None:
            g1 = "FAIL:no-kernel-row"
        else:
            k_bad = [k for k in ("lutrams", "srls", "dsp48", "ramb36", "ramb18")
                     if kernel[k] != 0]
            g1 = "PASS" if (not k_bad and not bad_prims) else \
                 f"FAIL:hier={k_bad} prims={bad_prims}"
        checks.append(("G1", bid, mode, "tmrtrim", g1, ""))

        # ---- G2: timing met; route completed before reports ----
        ok = (wns is not None and whs is not None and wns >= 0 and whs >= 0 and met)
        rok, rdet = route_before_reports(log_p)
        g2 = "PASS" if (ok and rok) else \
             f"FAIL:wns={wns} whs={whs} phrase={met} route={rdet}"
        checks.append(("G2", bid, mode, "tmrtrim", g2, rdet))

    # ---- G3: TZ == untrimmed T (6ffa9039f), instance rows byte-identical ----
    for m in MODES:
        bid = f"TZ-{m}"
        probs = []
        for rep in ("util_synth_hier.rpt", "util_impl_hier.rpt"):
            mine = os.path.join(work, bid, rep)
            ref = os.path.join(ref_dir, f"T-{m}", rep)
            if not (os.path.exists(mine) and os.path.exists(ref)):
                probs.append(f"missing {rep}")
                continue
            a, b = table_lines(mine), table_lines(ref)
            if a != b:
                ndiff = sum(1 for x, y in zip(a, b) if x != y) + abs(len(a) - len(b))
                first = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), -1)
                probs.append(f"{rep}: {ndiff} instance lines differ (first at row {first})")
        checks.append(("G3", bid, m, "tmrtrim",
                       "PASS" if not probs else "FAIL", "; ".join(probs)))

    # ---- G4: TT per-domain per-stage FF == card sec.1 table ----
    for m in MODES:
        bid = f"TT-{m}"
        p = parsed.get(bid)
        if not p or p["kernel"] is None:
            checks.append(("G4", bid, m, "tmrtrim", "FAIL", "no kernel row"))
            continue
        probs = []
        for d in (0, 1, 2):
            for j in range(12):
                r = next((r for r in p["rows"]
                          if r["inst"] == f"gen_dom[{d}].gen_st[{j}].u_st"), None)
                if r is None:
                    probs.append(f"d{d} st{j}: missing")
                elif r["ffs"] != STAGE_FF[m][j]:
                    probs.append(f"d{d} st{j}: FF={r['ffs']} want {STAGE_FF[m][j]}")
        det = "; ".join(probs[:10]) + (f" ... +{len(probs)-10}" if len(probs) > 10 else "")
        if probs and m == "CR" and all("st0: FF=41 want 42" in x for x in probs):
            # count-only match is NOT proof of cause. Per TRIM_review_B this
            # pattern is consistent with EITHER cross-domain FF merging
            # (single point of failure) OR constant-0 FF deletion with the
            # voter inputs tied to in-domain GND (no single point). The
            # read-only routed.dcp query in results/B_fix/ooc/xdomain/
            # established the latter for all 12 builds (zero cross-domain
            # wiring). Any future recurrence must be re-established by
            # netlist query, not inferred from counts.
            det += " [explained(pending-netlist-query): count pattern matches the TT-CR constant-0 FF deletion case; verify by routed.dcp voter-pin query before claiming any cause]"
        checks.append(("G4", bid, m, "tmrtrim",
                       "PASS" if not probs else "FAIL", det))

    # ---- G5: R[0], voters, output for TT builds ----
    for m in MODES:
        bid = f"TT-{m}"
        p = parsed.get(bid)
        if not p or p["kernel"] is None:
            checks.append(("G5", bid, m, "tmrtrim", "FAIL", "no kernel row"))
            continue
        rows = p["rows"]
        probs = []
        km = kept[m]
        # voters: 39 boundary + 1 terminal; FF=0; width per synth binding
        bv = inst_rows(rows, r"^gen_dom\[[012]\]\.[a-z0-9_\.\[\]]*\.u_vot$")
        tv = inst_rows(rows, r"^u_vot_out$")
        if len(bv) != 39:
            probs.append(f"boundary voters={len(bv)} want 39")
        if len(tv) != 1:
            probs.append(f"terminal voters={len(tv)} want 1")
        for r in bv + tv:
            if r["ffs"] != 0:
                probs.append(f"{r['inst']} FFs={r['ffs']} want 0")
        rnd = inst_rows(rows, r"^gen_dom\[[012]\]\.u_round$")
        if len(rnd) != 3:
            probs.append(f"u_round count={len(rnd)} want 3")
        for r in rnd:
            if r["ffs"] != 0:
                probs.append(f"{r['inst']} FFs={r['ffs']} want 0")
        # voter widths: g_v0t -> kept[0]; gen_votm[j] -> kept[j]; g_v12t -> kept[12];
        # terminal -> OUT_FF (unchanged).
        vwm = p["vwm"]
        wbad = []
        for r in bv + tv:
            inst = r["inst"]
            if inst == "u_vot_out":
                want = OUT_FF[m]
            elif ".g_v0t" in inst:
                want = km[0]
            elif ".g_v12t" in inst:
                want = km[12]
            elif ".gen_votm[" in inst:
                j = int(re.search(r"gen_votm\[(\d+)\]", inst).group(1))
                want = km[j]
            else:
                wbad.append(f"{inst}: unclassified position")
                continue
            base = voter_base_module(r["mod"])
            got = vwm.get(base)
            if got is None:
                wbad.append(f"{inst}: module {r['mod']} (base {base}) has no W binding")
            elif got != want:
                wbad.append(f"{inst}: W={got} want {want}")
        if wbad:
            probs.append(f"voter widths: {'; '.join(wbad[:8])}"
                         + (f" ... +{len(wbad)-8} more" if len(wbad) > 8 else ""))
        # domain FF totals equal
        dom_ff = {d: sum(r["ffs"] for r in rows
                         if re.match(rf"^gen_dom\[{d}\]\.", r["inst"]))
                  for d in (0, 1, 2)}
        if len(set(dom_ff.values())) != 1:
            probs.append(f"domain FF totals differ: {dom_ff}")
        # self row FF = 3 x kept[0] + output width
        sr = self_row(rows)
        want_self = 3 * km[0] + OUT_FF[m]
        if sr is None:
            probs.append("no self row found")
        elif sr["ffs"] != want_self:
            probs.append(f"self FFs={sr['ffs']} want {want_self} "
                         f"(3xR0={3*km[0]} + out={OUT_FF[m]})")
        det5 = "; ".join(probs)
        if probs and m == "CR" and probs == ["domain FF totals differ: {0: 607, 1: 606, 2: 606}"]:
            # count-only match is NOT proof of cause; see the G4 comment above.
            det5 += " [explained(pending-netlist-query): count pattern matches the TT-CR constant-0 FF deletion case; verify by routed.dcp voter-pin query before claiming any cause]"
        checks.append(("G5", bid, m, "tmrtrim",
                       "PASS" if not probs else "FAIL", det5))

    # ---- G6: TT-CR boundary-11/12 voter widths 30 and 17 ----
    p = parsed.get("TT-CR")
    if not p or p["kernel"] is None:
        checks.append(("G6", "TT-CR", "CR", "tmrtrim", "FAIL", "no kernel row"))
    else:
        vwm = p["vwm"]
        w11 = w12 = None
        for r in inst_rows(p["rows"], r"^gen_dom\[0\]\.[a-z0-9_\.\[\]]*\.u_vot$"):
            if ".gen_votm[11]" in r["inst"]:
                w11 = vwm.get(voter_base_module(r["mod"]))
            elif ".g_v12t" in r["inst"]:
                w12 = vwm.get(voter_base_module(r["mod"]))
        ok = (w11 == 30 and w12 == 17)
        checks.append(("G6", "TT-CR", "CR", "tmrtrim",
                       "PASS" if ok else "FAIL", f"b11 W={w11} want 30; b12 W={w12} want 17"))

    with open(os.path.join(outdir, "g_checks.tsv"), "w") as f:
        f.write("gate\tid\tmode\tkernel\tresult\tdetail\n")
        for c in checks:
            f.write("\t".join(str(x) for x in c) + "\n")
    with open(os.path.join(outdir, "g_checks.txt"), "w") as f:
        for c in checks:
            f.write(f"{c[0]} {c[1]:8s} {c[2]:3s} {c[3]:10s} {c[4]}  {c[5]}\n")
    npass = sum(1 for c in checks if c[4] == "PASS")
    nfail = sum(1 for c in checks if c[4].startswith("FAIL"))
    ninfo = sum(1 for c in checks if c[4] == "INFO")
    print(f"g_checks: {npass} PASS, {nfail} FAIL, {ninfo} INFO -> g_checks.tsv/txt")


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
# P3 gate checks G1-G5 -> g_checks.tsv + g_checks.txt.
# Usage: python3 -I -B g_checks.py <workdir> <outdir> [anchor_impl_hier.rpt]
# Parses util_impl_hier.rpt / util_impl.rpt / timing_summary.rpt / ooc.log only.
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from mk_p3_table import parse_hier, parse_timing, BUILDS, KIND

SINGLE = {"CR", "LR", "LV"}
DUAL = {"CV", "HR", "HV"}
PRIM_ROW = re.compile(r"^\|\s*([A-Za-z0-9_]+)\s*\|\s*\d+\s*\|")
BAD_PRIM = re.compile(r"^(RAM|SRL|DSP)")


def parse_primitives(path):
    """Ref Names from util_impl.rpt section '8. Primitives'.
    The TOC also lists '8. Primitives'; the real section header is followed
    by a '-----' underline, the TOC entry is not — require that lookahead."""
    names = []
    lines = open(path, errors="replace").read().splitlines()
    in_sec = False
    for i, line in enumerate(lines):
        if re.match(r"^\s*8\.\s+Primitives\s*$", line):
            nxt = lines[i + 1] if i + 1 < len(lines) else ""
            if re.match(r"^\s*-{3,}", nxt):
                in_sec = True
                continue
        if in_sec:
            if re.match(r"^\s*9\.\s+", line):
                break
            m = PRIM_ROW.match(line.strip())
            if m:
                names.append(m.group(1))
    return names


def child_rows(rows, pat):
    rx = re.compile(pat)
    return [r for r in rows if rx.match(r["inst"])]


def lut_pos(r):
    return r["total_luts"]


def rowkey(r):
    """Comparison key: top rows get a common '(top)' key (wrapper names
    differ between designs); everything else keys on instance name."""
    return "(top)" if r["mod"] == "(top)" else r["inst"]


def amap_of(rows):
    return {rowkey(r): r for r in rows}


def main():
    work, outdir = sys.argv[1], sys.argv[2]
    anchor_path = sys.argv[3] if len(sys.argv) > 3 else None
    os.makedirs(outdir, exist_ok=True)
    checks = []  # (gate, id, mode, kernel, result, detail)

    parsed = {}
    for bid in BUILDS:
        d = os.path.join(work, bid)
        hier_p = os.path.join(d, "util_impl_hier.rpt")
        impl_p = os.path.join(d, "util_impl.rpt")
        tim_p = os.path.join(d, "timing_summary.rpt")
        rows, kernel, top = parse_hier(hier_p)
        wns, whs, met = parse_timing(tim_p)
        prims = parse_primitives(impl_p) if os.path.exists(impl_p) else []
        bad_prims = [p for p in prims if BAD_PRIM.match(p)]
        kind, mode = KIND[bid]
        parsed[bid] = dict(rows=rows, kernel=kernel, top=top, wns=wns,
                           whs=whs, met=met, prims=prims, bad_prims=bad_prims)

        # ---- G1: no LUTRAM/SRL/DSP48/RAMB* anywhere ----
        if kernel is None:
            g1 = "FAIL:no-kernel-row"
        else:
            k_bad = [k for k in ("lutrams", "srls", "dsp48", "ramb36", "ramb18") if kernel[k] != 0]
            g1 = "PASS" if (not k_bad and not bad_prims) else \
                 f"FAIL:hier={k_bad} prims={bad_prims}"
        checks.append(("G1", bid, mode, kind, g1, ""))

        # ---- G2: timing met ----
        ok = (wns is not None and whs is not None and wns >= 0 and whs >= 0 and met)
        g2 = "PASS" if ok else f"FAIL:wns={wns} whs={whs} phrase={met}"
        checks.append(("G2", bid, mode, kind, g2, ""))

    # ---- G3: A0 anchor reproduction ----
    a0 = parsed.get("A0")
    if a0 and a0["kernel"]:
        kl, kf = a0["kernel"]["total_luts"], a0["kernel"]["ffs"]
        if kl == 2641 and kf == 1060:
            checks.append(("G3", "A0", "—", "v4-anchor", "PASS", f"{kl}/{kf}"))
        else:
            detail = f"got {kl}/{kf} want 2641/1060"
            if anchor_path and os.path.exists(anchor_path):
                arows, _, _ = parse_hier(anchor_path)
                amap = amap_of(arows)
                diffs = []
                for r in a0["rows"]:
                    ar = amap.get(rowkey(r))
                    if ar is None:
                        diffs.append(f"{rowkey(r)} ({r['mod']}): only-in-A0 luts={r['total_luts']} ff={r['ffs']}")
                    elif ar["total_luts"] != r["total_luts"] or ar["ffs"] != r["ffs"]:
                        diffs.append(f"{rowkey(r)} ({r['mod']}): anchor {ar['total_luts']}/{ar['ffs']} vs A0 {r['total_luts']}/{r['ffs']}")
                for k in amap:
                    if k not in {rowkey(r) for r in a0["rows"]}:
                        diffs.append(f"{k}: only-in-anchor luts={amap[k]['total_luts']} ff={amap[k]['ffs']}")
                detail += " | " + "; ".join(diffs) if diffs else " | no per-instance diff"
            checks.append(("G3", "A0", "—", "v4-anchor", "FAIL", detail))
    else:
        checks.append(("G3", "A0", "—", "v4-anchor", "FAIL", "no kernel row"))

    # ---- G4: R-CR vs A0 per-instance ----
    rcr, a0p = parsed.get("R-CR"), parsed.get("A0")
    if rcr and a0p and rcr["kernel"] and a0p["kernel"]:
        amap = amap_of(a0p["rows"])
        diffs = []
        for r in rcr["rows"]:
            ar = amap.get(rowkey(r))
            if ar is None:
                diffs.append(f"{rowkey(r)} ({r['mod']}): only-in-RCR luts={r['total_luts']} ff={r['ffs']}")
            elif ar["total_luts"] != r["total_luts"] or ar["ffs"] != r["ffs"]:
                diffs.append(f"{rowkey(r)} ({r['mod']}): A0 {ar['total_luts']}/{ar['ffs']} -> R-CR {r['total_luts']}/{r['ffs']}")
        for k in amap:
            if k not in {rowkey(r) for r in rcr["rows"]}:
                diffs.append(f"{k}: only-in-A0 luts={amap[k]['total_luts']} ff={amap[k]['ffs']}")
        # verdict: informational (not required equal); PASS means comparison produced
        checks.append(("G4", "R-CR", "CR", "rsr", "INFO", f"{len(diffs)} differing rows: " + "; ".join(diffs)))
    else:
        checks.append(("G4", "R-CR", "CR", "rsr", "FAIL", "missing rows"))

    # ---- G5: structure ----
    for bid in BUILDS:
        p = parsed.get(bid)
        if not p or p["kernel"] is None:
            checks.append(("G5", bid, KIND[bid][1], KIND[bid][0], "FAIL", "no kernel row"))
            continue
        kind, mode = KIND[bid]
        rows = [r for r in p["rows"] if r["inst"] != "u_dut" or True]
        # rows under kernel: all hier rows except top-level wrapper row
        sub = [r for r in p["rows"] if r["inst"] not in (p["top"]["inst"] if p["top"] else "")]
        probs = []
        if kind == "rsr":
            st = child_rows(sub, r"^g_st\[\d+\]\.u_st$")
            out = child_rows(sub, r"^g_out\[\d+\]\.u_out$")
            ctrl = child_rows(sub, r"^u_ctrl$")
            if len(st) != 13:
                probs.append(f"g_st count={len(st)} want 13")
            if len(out) != 3:
                probs.append(f"g_out count={len(out)} want 3")
            if len(ctrl) != 1:
                probs.append(f"u_ctrl count={len(ctrl)} want 1")
            for r in st + out + ctrl:
                if r["total_luts"] <= 0:
                    probs.append(f"{r['inst']} LUTs={r['total_luts']}")
            want_ff = 13 if mode in SINGLE else 25
            for r in out:
                if r["ffs"] != want_ff:
                    probs.append(f"{r['inst']} FFs={r['ffs']} want {want_ff} ({mode})")
        elif kind == "unprot":
            st = child_rows(sub, r"^g_st\[\d+\]\.u_st$")
            out = child_rows(sub, r"^u_out$")
            if len(st) != 12:
                probs.append(f"g_st count={len(st)} want 12")
            if len(out) != 1:
                probs.append(f"u_out count={len(out)} want 1")
            for r in st + out:
                if r["total_luts"] <= 0:
                    probs.append(f"{r['inst']} LUTs={r['total_luts']}")
            want_ff = 13 if mode in SINGLE else 25
            for r in out:
                if r["ffs"] != want_ff:
                    probs.append(f"{r['inst']} FFs={r['ffs']} want {want_ff} ({mode})")
        else:
            continue  # A0: G5 is modes-kernel structure only
        checks.append(("G5", bid, mode, kind, "PASS" if not probs else "FAIL", "; ".join(probs)))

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

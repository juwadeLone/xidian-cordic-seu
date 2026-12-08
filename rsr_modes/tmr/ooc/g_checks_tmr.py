#!/usr/bin/env python3
# TMR card gate checks G1-G5 -> g_checks.tsv + g_checks.txt (+ g4_compare.tsv).
# Usage: python3 -I -B g_checks_tmr.py <workdir> <outdir>
# Parses util_impl_hier.rpt / util_impl.rpt / timing_summary.rpt / ooc.log only.
# Evidence layer: synthesis + routed OOC reports (Vivado 2018.3, xc7k325tffg900-2).
import os
import re
import sys
from collections import Counter

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from mk_p4_table import parse_hier, parse_timing, BUILDS, KIND, MODES

SINGLE = {"CR", "LR", "LV"}
DUAL = {"CV", "HR", "HV"}
PRIM_ROW = re.compile(r"^\|\s*([A-Za-z0-9_]+)\s*\|\s*\d+\s*\|")
BAD_PRIM = re.compile(r"^(RAM|SRL|DSP)")
W_BOUND_RE = re.compile(r"Parameter\s+W\s+bound\s+to:\s*(\d+)")
SYNTH_MOD_RE = re.compile(r"synthesizing module '(tmr_voter[a-zA-Z0-9_]*)'")

# Expected tmr_voter W per boundary position (DESIGN_TMR.md sec.2 / card 3.2).
# Vivado binds parameters once per parameterized module, not per instance, so
# widths are verified per instance POSITION: instance path -> boundary -> W,
# with module->W recovered by stripping the per-instance '__N' suffix and
# matching the synth-log 'synthesizing module' + 'Parameter W bound' pair.
MID_W = {"CR": 58}
for _m in ("CV", "LR", "LV", "HR", "HV"):
    MID_W[_m] = 57
VOT_W = {
    #        b0   b1..11  b12   terminal
    "CR": {"b0": 20, "mid": 58, "b12": 21, "term": 13},
    "CV": {"b0": 39, "mid": 57, "b12": 38, "term": 25},
    "LR": {"b0": 57, "mid": 57, "b12": 20, "term": 13},
    "LV": {"b0": 39, "mid": 57, "b12": 19, "term": 13},
    "HR": {"b0": 19, "mid": 57, "b12": 39, "term": 25},
    "HV": {"b0": 39, "mid": 57, "b12": 38, "term": 25},
}
# R[0] register FF per domain = boundary-0 voter width (DESIGN_TMR.md sec.3).
B0_FF = {"CR": 20, "CV": 39, "LR": 57, "LV": 39, "HR": 19, "HV": 39}
OUT_FF = {"CR": 13, "CV": 25, "LR": 13, "LV": 13, "HR": 25, "HV": 25}
SUFFIX_RE = re.compile(r"__\d+$")


def parse_primitives(path):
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


def parse_voter_module_w(logpath):
    """Map synth-log tmr_voter module name -> bound W.
    'synthesizing module X' is followed (within a few lines) by
    'Parameter W bound to: N'.  Returns {module_name: W}."""
    out = {}
    if not os.path.exists(logpath):
        return out
    pending = None
    with open(logpath, errors="replace") as f:
        for line in f:
            m = SYNTH_MOD_RE.search(line)
            if m:
                pending = m.group(1)
                continue
            if pending:
                w = W_BOUND_RE.search(line)
                if w:
                    out[pending] = int(w.group(1))
                    pending = None
                elif "synthesizing module" in line or "done synthesizing" in line:
                    pending = None
    return out


def voter_base_module(modname):
    """Strip the per-instance '__N' suffix Vivado appends in hier reports."""
    return SUFFIX_RE.sub("", modname)


def rowkey(r):
    return "(top)" if r["mod"] == "(top)" else r["inst"]


def amap_of(rows):
    return {rowkey(r): r for r in rows}


def inst_rows(rows, pat):
    rx = re.compile(pat)
    return [r for r in rows if rx.match(r["inst"])]


def self_row(rows):
    """The '(u_dut)' / '(u_tmr)' self-logic row (parent module's own regs)."""
    for r in rows:
        if r["inst"].startswith("(") and r["inst"].endswith(")"):
            return r
    return None


def main():
    work, outdir = sys.argv[1], sys.argv[2]
    os.makedirs(outdir, exist_ok=True)
    checks = []   # (gate, id, mode, kernel, result, detail)
    parsed = {}
    g4_lines = []

    for bid in BUILDS:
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
        kind, mode = KIND[bid][0], KIND[bid][1]
        # kernel row: same selection as mk_p4_table
        if kind in ("tc", "tc2"):
            kernel = top
        else:
            kernel = next((r for r in rows if r["inst"] == "u_dut"
                           and KIND[bid][2] in r["mod"]), None)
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
        checks.append(("G1", bid, mode, kind, g1, ""))

        # ---- G2: timing met ----
        ok = (wns is not None and whs is not None and wns >= 0 and whs >= 0 and met)
        g2 = "PASS" if ok else f"FAIL:wns={wns} whs={whs} phrase={met}"
        checks.append(("G2", bid, mode, kind, g2, ""))

    # ---- G3: A0 anchor reproduction; TC/TC2 record-only ----
    a0 = parsed.get("A0")
    if a0 and a0["kernel"]:
        kl, kf = a0["kernel"]["total_luts"], a0["kernel"]["ffs"]
        if kl == 2641 and kf == 1060:
            checks.append(("G3", "A0", "—", "v4-anchor", "PASS", f"{kl}/{kf}"))
        else:
            checks.append(("G3", "A0", "—", "v4-anchor", "FAIL",
                           f"got {kl}/{kf} want 2641/1060"))
    else:
        checks.append(("G3", "A0", "—", "v4-anchor", "FAIL", "no kernel row"))
    for bid in ("TC", "TC2"):
        p = parsed.get(bid)
        if p and p["kernel"]:
            checks.append(("G3", bid, "—", KIND[bid][0], "INFO",
                           f"record-only {p['kernel']['total_luts']}/{p['kernel']['ffs']}"))
        else:
            checks.append(("G3", bid, "—", KIND[bid][0], "FAIL", "no kernel row"))

    # ---- G4: T-CR vs TC per-instance comparison (informational rollup) ----
    tcr, tc = parsed.get("T-CR"), parsed.get("TC")
    if tcr and tc and tcr["kernel"] and tc["kernel"]:
        # T-CR categories (per DESIGN_TMR.md hierarchy)
        t_pats = [
            ("pre",        r"^gen_dom\[\d\]\.u_pre$"),
            ("stage",      r"^gen_dom\[\d\]\.gen_st\[\d+\]\.u_st$"),
            ("boundary_v", r"^gen_dom\[\d\]\.(g_v0_\w+|gen_votm\[\d+\]\.g_\w+|g_v12_\w+)\.u_vot$"),
            ("round",      r"^gen_dom\[\d\]\.u_round$"),
            ("term_voter", r"^u_vot_out$"),
        ]
        c_pats = [
            ("pre",        r"^gen_dom\[\d\]\.u_fold$"),
            ("stage",      r"^gen_dom\[\d\]\.gen_st\[\d+\]\.u_iter$"),
            ("boundary_v", r"^gen_dom\[\d\]\.(gen_vot.*\.u_vot|u_vot0)$"),
            ("round",      r"^gen_dom\[\d\]\.u_round$"),
            ("term_voter", r"^u_vot_out$"),
        ]
        amap_t = amap_of(tcr["rows"])
        amap_c = amap_of(tc["rows"])
        hdr = "category\ttcr_instances\ttcr_luts\ttcr_ffs\ttc_instances\ttc_luts\ttc_ffs"
        g4_lines.append(hdr)
        for (tn, tp), (cn, cp) in zip(t_pats, c_pats):
            tr = [(tn, r) for r in inst_rows(tcr["rows"], tp)]
            cr = [(cn, r) for r in inst_rows(tc["rows"], cp)]
            tl = sum(r["total_luts"] for _, r in tr)
            tf = sum(r["ffs"] for _, r in tr)
            cl = sum(r["total_luts"] for _, r in cr)
            cf = sum(r["ffs"] for _, r in cr)
            g4_lines.append(f"{tn}\t{len(tr)}\t{tl}\t{tf}\t{len(cr)}\t{cl}\t{cf}")
            # per-instance name-set diff summary (first 10)
            tnames = {r["inst"] for _, r in tr}
            cnames = {r["inst"] for _, r in cr}
            only_t = sorted(tnames - cnames)[:10]
            only_c = sorted(cnames - tnames)[:10]
            if only_t or only_c:
                g4_lines.append(f"  only_in_T-CR({len(tnames-cnames)}): {only_t}")
                g4_lines.append(f"  only_in_TC({len(cnames-tnames)}): {only_c}")
        # self rows + top rows
        for tag, rr in (("T-CR", tcr), ("TC", tc)):
            sr = self_row(rr["rows"])
            g4_lines.append(f"{tag} self_row inst={sr['inst'] if sr else '?'} "
                            f"luts={sr['total_luts'] if sr else '?'} ffs={sr['ffs'] if sr else '?'} "
                            f"top={rr['top']['total_luts'] if rr['top'] else '?'}/{rr['top']['ffs'] if rr['top'] else '?'}")
        checks.append(("G4", "T-CR", "CR", "tmr", "INFO",
                       f"see g4_compare.tsv ({len(g4_lines)-1} lines)"))
    else:
        checks.append(("G4", "T-CR", "CR", "tmr", "FAIL", "missing T-CR or TC rows"))

    # ---- G5: TMR structure ----
    for bid in [f"T-{m}" for m in MODES]:
        p = parsed.get(bid)
        mode = bid[2:]
        if not p or p["kernel"] is None:
            checks.append(("G5", bid, mode, "tmr", "FAIL", "no kernel row"))
            continue
        rows = p["rows"]
        probs = []
        # 3 domains x 12 stages, each LUT>0
        st = inst_rows(rows, r"^gen_dom\[[012]\]\.gen_st\[\d+\]\.u_st$")
        if len(st) != 36:
            probs.append(f"stage instances={len(st)} want 36")
        for r in st:
            if r["total_luts"] <= 0:
                probs.append(f"{r['inst']} LUTs={r['total_luts']}")
        # 3 u_pre (comb): T-CR each LUT>0; other modes record-only
        pre = inst_rows(rows, r"^gen_dom\[[012]\]\.u_pre$")
        if len(pre) != 3:
            probs.append(f"u_pre count={len(pre)} want 3")
        if mode == "CR":
            for r in pre:
                if r["total_luts"] <= 0:
                    probs.append(f"{r['inst']} LUTs={r['total_luts']} (CR u_pre must be >0)")
        # 3 u_round (comb, FF=0)
        rnd = inst_rows(rows, r"^gen_dom\[[012]\]\.u_round$")
        if len(rnd) != 3:
            probs.append(f"u_round count={len(rnd)} want 3")
        for r in rnd:
            if r["ffs"] != 0:
                probs.append(f"{r['inst']} FFs={r['ffs']} want 0")
        # boundary voters: 39 (3 domains x 13 boundaries) + 1 terminal = 40
        bv = inst_rows(rows, r"^gen_dom\[[012]\]\.[a-z0-9_\.\[\]]*\.u_vot$")
        tv = inst_rows(rows, r"^u_vot_out$")
        if len(bv) != 39:
            probs.append(f"boundary voters={len(bv)} want 39")
        if len(tv) != 1:
            probs.append(f"terminal voters={len(tv)} want 1")
        voters = bv + tv
        for r in voters:
            if r["ffs"] != 0:
                probs.append(f"{r['inst']} FFs={r['ffs']} want 0")
        # voter widths per boundary position (synth-log param binding ->
        # module->W; hier module name minus '__N' suffix -> module)
        vwm = p["vwm"]
        exp = VOT_W[mode]
        wbad = []
        for r in voters:
            inst = r["inst"]
            if inst == "u_vot_out":
                pos, want = "term", exp["term"]
            elif ".g_v0_" in inst:
                pos, want = "b0", exp["b0"]
            elif ".g_v12_" in inst:
                pos, want = "b12", exp["b12"]
            elif ".gen_votm[" in inst:
                pos, want = "mid", exp["mid"]
            else:
                wbad.append(f"{inst}: unclassified position")
                continue
            base = voter_base_module(r["mod"])
            got = vwm.get(base)
            if got is None:
                wbad.append(f"{inst}: module {r['mod']} (base {base}) has no W binding")
            elif got != want:
                wbad.append(f"{inst}: W={got} want {want} ({pos})")
        if wbad:
            probs.append(f"voter widths: {'; '.join(wbad[:8])}"
                         + (f" ... +{len(wbad)-8} more" if len(wbad) > 8 else ""))
        # per-domain FF totals equal (sum of all gen_dom[d].* instance FFs)
        dom_ff = {d: sum(r["ffs"] for r in rows
                         if re.match(rf"^gen_dom\[{d}\]\.", r["inst"]))
                  for d in (0, 1, 2)}
        if len(set(dom_ff.values())) != 1:
            probs.append(f"domain FF totals differ: {dom_ff}")
        # R[0] + output regs live in the module self row '(u_dut)':
        # self FF must equal 3*b0w + out_ff exactly.
        sr = self_row(rows)
        want_self = 3 * B0_FF[mode] + OUT_FF[mode]
        if sr is None:
            probs.append("no self row found")
        elif sr["ffs"] != want_self:
            probs.append(f"self FFs={sr['ffs']} want {want_self} "
                         f"(3xR0={3*B0_FF[mode]} + out={OUT_FF[mode]})")
        checks.append(("G5", bid, mode, "tmr",
                       "PASS" if not probs else "FAIL", "; ".join(probs)))

    with open(os.path.join(outdir, "g_checks.tsv"), "w") as f:
        f.write("gate\tid\tmode\tkernel\tresult\tdetail\n")
        for c in checks:
            f.write("\t".join(str(x) for x in c) + "\n")
    with open(os.path.join(outdir, "g_checks.txt"), "w") as f:
        for c in checks:
            f.write(f"{c[0]} {c[1]:8s} {c[2]:3s} {c[3]:10s} {c[4]}  {c[5]}\n")
    with open(os.path.join(outdir, "g4_compare.tsv"), "w") as f:
        f.write("\n".join(g4_lines) + "\n")
    npass = sum(1 for c in checks if c[4] == "PASS")
    nfail = sum(1 for c in checks if c[4].startswith("FAIL"))
    ninfo = sum(1 for c in checks if c[4] == "INFO")
    print(f"g_checks: {npass} PASS, {nfail} FAIL, {ninfo} INFO -> g_checks.tsv/txt, g4_compare.tsv")


if __name__ == "__main__":
    main()

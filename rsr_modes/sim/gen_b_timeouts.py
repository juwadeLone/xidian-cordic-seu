#!/usr/bin/env python3
"""Generate B_timeouts.tsv for run_p2.sh segment B from an A-segment timing.tsv.

Usage: python3 -I -B rsr_modes/sim/gen_b_timeouts.py <a_timing_tsv> <out_tsv>

For every B-segment run it finds the reference A-segment run in timing.tsv,
estimates the B workload as a_time_s * workload_ratio (all vector / stuck /
scenario / mask file row counts are read from disk -- nothing is hardcoded),
and emits timeout_s = max(60, ceil(10 * est_s)) (the TASK.md 10x bound).

Run plusargs (NRAND / HNVEC / NVEC / OOR / SCEN) are parsed from run_p2.sh so
the workload model follows the actual commands; mask-file row counts are read
from health_masks_{a,zero,b,rov}.txt.

Output TSV columns:
  b_run  a_ref  a_time_s  workload_ratio  est_s  timeout_s
(ratio %.4f, est_s %.2f, timeout_s integer).
"""
import math
import re
import sys
from pathlib import Path

SIM = Path(__file__).resolve().parent            # rsr_modes/sim
ROOT = SIM.parents[1]                             # repo root
VDIR = SIM / "vectors_modes"
V4DIR = ROOT / "rsr_v4p" / "sim" / "vectors_v2"
RUN_P2 = SIM / "run_p2.sh"
MODES = ["CR", "CV", "LR", "LV", "HR", "HV"]      # run_p2.sh MODES order
SCEN_ALL = ["clean_roving", "static_en0", "forceload_ce"]
OOR_CAPABLE = {"CV", "LV", "HV"}                  # run_p2.sh VEC_MODES / oor_of()
# mask files used by the A/B health runs (row counts read from disk)
MASK_A = "health_masks_a.txt"        # A5 static + A5a roving (3 masks)
MASK_ZERO = "health_masks_zero.txt"  # A5b static all-vectors (1 mask)
MASK_B = "health_masks_b.txt"        # B4 static (92 masks)
MASK_ROV = "health_masks_rov.txt"    # B5 roving (7 masks)


def rows(path):
    """Non-blank line count of a text file."""
    n = 0
    with open(path, "r", encoding="ascii", errors="replace") as f:
        for ln in f:
            if ln.strip():
                n += 1
    return n


def load_timing(path):
    """timing.tsv -> {run_name: seconds}."""
    t = {}
    with open(path, "r", encoding="ascii") as f:
        for ln in f:
            ln = ln.rstrip("\n")
            if not ln.strip():
                continue
            p = ln.split("\t")
            if len(p) >= 2:
                t[p[0]] = float(p[1])
    return t


def load_plusargs():
    """Parse run_p2.sh run_xsim call sites -> {log_name: {plusarg: value}}.

    run_xsim <snap> <logname> <stopfail> <tmo> [-testplusarg K=V ...]
    Lines may be continued with backslash; they are joined first.  Log names
    and snapshot names are quoted and may contain the loop variable $m /
    ${m}; quotes are stripped and $m-templates are expanded over MODES so
    lookups use concrete names like A4_CV_clean_roving.
    """
    text = RUN_P2.read_text(encoding="ascii")
    # join backslash-continued lines
    logical = []
    buf = ""
    for raw in text.splitlines():
        line = raw.rstrip()
        if line.endswith("\\"):
            buf += line[:-1] + " "
        else:
            logical.append(buf + line)
            buf = ""
    if buf:
        logical.append(buf)
    pa = {}
    for ln in logical:
        ln = ln.strip()
        if not ln.startswith("run_xsim"):
            continue
        toks = ln.split()
        if len(toks) < 5:
            continue
        name = toks[2].strip('"')
        d = {}
        for i, tok in enumerate(toks):
            if tok == "-testplusarg" and i + 1 < len(toks):
                m = re.fullmatch(r"([A-Za-z_]+)=(.*)", toks[i + 1])
                if m:
                    d[m.group(1)] = m.group(2).strip('"')
        pa[name] = d
    # expand $m / ${m} templates over MODES
    expanded = {}
    for name, d in pa.items():
        if ("$m" in name) or ("${m}" in name):
            for m in MODES:
                expanded[name.replace("${m}", m).replace("$m", m)] = d
        else:
            expanded[name] = d
    return expanded


def plus(pa, run, key, default):
    return pa.get(run, {}).get(key, default)


def mask_lines(name):
    return rows(SIM / name)


def vec_scen_lines(mode, scen):
    return rows(VDIR / ("%s_%s.vec" % (mode, scen)))


def vec_file_rows(mode, kind):
    """kind 'in' -> <M>_in.txt ; 'oor' -> <M>OOR_in.txt."""
    if kind == "in":
        return rows(VDIR / ("%s_in.txt" % mode))
    return rows(VDIR / ("%sOOR_in.txt" % mode))


def health_per_mask_vecs(mode, run, pa):
    """Vectors exercised per mask in a PART_HEALTH run: IN (+OOR if enabled).

    HNVEC=0 means all vectors in file; HNVEC>0 caps at min(HNVEC, file rows).
    HOOR is always passed as $o = oor_of(mode), i.e. 1 exactly for the
    OOR-capable modes, so OOR inclusion is mode membership (same for the
    unprotected OOR plusarg).
    """
    hnvec = int(plus(pa, run, "HNVEC", "4096"))
    oor = mode in OOR_CAPABLE
    nin = vec_file_rows(mode, "in")
    per = nin if hnvec == 0 else min(hnvec, nin)
    if oor:
        noor = vec_file_rows(mode, "oor")
        per += noor if hnvec == 0 else min(hnvec, noor)
    return per


def unprot_vecs(mode, run, pa):
    """Vectors exercised by a tb_unprot run: IN (+OOR if enabled).

    NVEC=0 means all vectors in file; OOR is always $o = oor_of(mode).
    """
    nvec = int(plus(pa, run, "NVEC", "4096"))
    oor = mode in OOR_CAPABLE
    nin = vec_file_rows(mode, "in")
    per = nin if nvec == 0 else min(nvec, nin)
    if oor:
        noor = vec_file_rows(mode, "oor")
        per += noor if nvec == 0 else min(nvec, noor)
    return per


def scen_set(run, pa):
    """Scenario .vec set a PART_CLEAN run exercises (SCEN plusarg or all three)."""
    s = plus(pa, run, "SCEN", "")
    return [s] if s else list(SCEN_ALL)


def build(pa):
    """Return [(b_run, a_ref, a_time_lookup_key, ratio), ...] in B-run order."""
    specs = []

    def add(b_run, a_ref, ratio):
        specs.append((b_run, a_ref, ratio))

    # ---- B1: all modes clean scenarios ----
    for m in MODES:
        b_run = "B1_%s_clean" % m
        a_ref = "A1_CR_clean" if m == "CR" else "A4_%s_clean_roving" % m
        b_lines = sum(vec_scen_lines(m, s) for s in SCEN_ALL)
        a_lines = sum(vec_scen_lines(m, s) for s in scen_set(a_ref, pa))
        add(b_run, a_ref, b_lines / a_lines)

    # ---- B2: all modes F1-F23 (cycle counts identical to A2_CR_F1_F23) ----
    for m in MODES:
        add("B2_%s_F1_F23" % m, "A2_CR_F1_F23", 1.0)

    # ---- B3 / B3n: tb_cr_equiv (3 v4 scenarios + NRAND random/selftest) ----
    s_lines = sum(rows(V4DIR / ("%s.vec" % s)) for s in SCEN_ALL)
    for b_run, a_ref in (("B3_equiv", "A3_equiv"),
                         ("B3n_equiv_selftest", "A3n_equiv_selftest")):
        nrand_a = float(plus(pa, a_ref, "NRAND", "0"))
        nrand_b = float(plus(pa, b_run, "NRAND", "0"))
        add(b_run, a_ref, (s_lines + nrand_b) / (s_lines + nrand_a))

    # ---- B4: static masks, all vectors ----
    for m in MODES:
        b_run = "B4_%s_static" % m
        if m in ("CR", "HR"):
            a_ref = "A5_%s_static" % m
            a_masks = mask_lines(MASK_A)
        else:
            a_ref = "A5b_%s_static_all" % m
            a_masks = mask_lines(MASK_ZERO)
        b_masks = mask_lines(MASK_B)
        ratio = (b_masks * health_per_mask_vecs(m, b_run, pa)) / \
                (a_masks * health_per_mask_vecs(m, a_ref, pa))
        add(b_run, a_ref, ratio)

    # ---- B5: roving masks, all vectors ----
    for m in MODES:
        b_run = "B5_%s_roving" % m
        a_ref = "A5a_%s_roving" % m
        a_masks = mask_lines(MASK_A)
        b_masks = mask_lines(MASK_ROV)
        ratio = (b_masks * health_per_mask_vecs(m, b_run, pa)) / \
                (a_masks * health_per_mask_vecs(m, a_ref, pa))
        add(b_run, a_ref, ratio)

    # ---- B6: unprotected kernel, all vectors ----
    for m in MODES:
        b_run = "B6_%s_unprot" % m
        a_ref = "A6_%s_unprot" % m
        ratio = unprot_vecs(m, b_run, pa) / unprot_vecs(m, a_ref, pa)
        add(b_run, a_ref, ratio)

    # ---- B78: R0+C stuck cases ----
    for m in MODES:
        b_run = "B78_%s_stuck" % m
        a_ref = "A7_%s_stuck" % m
        a_cases = rows(SIM / ("stuck_%s.txt" % m))
        b_cases = rows(SIM / ("stuck_b_%s.txt" % m))
        add(b_run, a_ref, b_cases / a_cases)

    return specs


def main():
    if len(sys.argv) != 3:
        print("usage: gen_b_timeouts.py <a_timing_tsv> <out_b_timeouts_tsv>",
              file=sys.stderr)
        sys.exit(2)
    a_timing_path, out_path = sys.argv[1], sys.argv[2]
    timing = load_timing(a_timing_path)
    pa = load_plusargs()
    specs = build(pa)
    missing = [s[1] for s in specs if s[1] not in timing]
    if missing:
        print("gen_b_timeouts: A-reference runs missing from %s: %s"
              % (a_timing_path, ", ".join(sorted(set(missing)))), file=sys.stderr)
        sys.exit(1)
    out = ["b_run\ta_ref\ta_time_s\tworkload_ratio\test_s\ttimeout_s"]
    for b_run, a_ref, ratio in specs:
        a_time = timing[a_ref]
        est = a_time * ratio
        timeout = max(60, math.ceil(10.0 * est))
        out.append("%s\t%s\t%d\t%.4f\t%.2f\t%d"
                   % (b_run, a_ref, int(round(a_time)), ratio, est, timeout))
    Path(out_path).write_text("\n".join(out) + "\n", encoding="ascii")
    print("GEN_B_TIMEOUTS wrote %s (%d runs)" % (out_path, len(specs)))


if __name__ == "__main__":
    main()

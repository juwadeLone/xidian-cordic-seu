#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Classify RSR-v4P v4 E-bits from census_bits.tsv.gz and draw deterministic single-fault target pools.

Exact same population & exclusion rules as RSR-v4P v3 / v2 / v1 / RSR v3.2 / Sc-D:
  - population == 'dut_columns'
  - category == 'dut' (excludes iface / iface_clock / const / unused / ecc/word50)
"""
from __future__ import annotations

import argparse
import csv
import gzip
import hashlib
import json
import re
import sys
from collections import Counter
from pathlib import Path

ST_RE = re.compile(r"^u_dut/g_st\[(\d+)\]\.u_st/(.+)$")
CTRL_RE = re.compile(r"^u_dut/u_ctrl/")
RB_RE = re.compile(r"^u_dut/rb")
FOLD_RE = re.compile(r"^u_dut/(zq|z0|z0_d|neg0|v0|Rx\[0\]|Ry\[0\]|Rz\[0\]|Rn\[0\]|Rv\[0\]|sq_r0|v_r0|i_phase|fold)")
OUT_RE = re.compile(
    r"^u_dut/(g_out\[\d+\]\.u_out/|sin_tmr|val_tmr|sin_q|valid_q|y_src|n_src|v_src|y_ext|rr|rsat|oo|sel_out|o_sin|o_valid)"
)
CMP_RE = re.compile(
    r"^u_dut/(mis_r|mis_ph_r|mis_bg_|mis_comb|idx_lhs|idx_sa|use_r0|"
    r"sq_lhs_st|v_lhs_st|sig_lhs|v_lhs|sq_rhs_c|v_rhs_c|sa_rhs|va_rhs|sig_rhs|v_rhs|"
    r"active_cmp|cmp_ph|bg_s|bg_p|bg_pv|bg_en)"
)


def classify_obj(name: str) -> tuple[str, str]:
    if not name or name in ("<const0>", "<const1>", "GLOBAL_LOGIC0", "GLOBAL_LOGIC1"):
        return "const", ""
    if not name.startswith("u_dut/"):
        return "board", ""
    m = ST_RE.match(name)
    if m:
        st, sub = m.group(1), m.group(2)
        sl = sub.lower()
        # Uniform dual-point stride-10 signature cells/nets (sa_o, sq_out_o, pre-FF sq_q / vq_q, post-FF g_sq_last)
        if ("sa_o" in sl) or ("sq_out_o" in sl) or ("sig57" in sl) or ("sq_q" in sl) or ("vq_q" in sl) or ("sq_d" in sl) or sl.startswith(("g_sq_pre.", "g_sq_last.")):
            return "stage_sig", st
        # Private input bypass MUX cells/nets (g_in1/g_in2/g_in3, mx/my/mz/mn/mv, sel1/2/3)
        if sl.startswith(("g_in1.", "g_in2.", "g_in3.")) or re.match(r"^sel[123]", sl):
            return "stage_byp", st
        # rb register inside stage
        if sl.startswith("g_rb.") or sl.startswith("rb_"):
            return "rb", st
        # Stage output FF cells and their output trunk nets (q_x[k], q_y[k], q_z[k], q_neg, q_v)
        if "_i_" not in sl and re.match(r"^q_(x|y|z|neg|v)(_reg)?(\[\d+\])?$", sl):
            return "stage_reg", st
        return "stage_add", st
    if CTRL_RE.match(name):
        return "ctrl", ""
    if RB_RE.match(name):
        return "rb", ""
    if CMP_RE.match(name):
        return "cmp", ""
    if OUT_RE.match(name):
        return "output", ""
    if FOLD_RE.match(name):
        return "fold", ""
    if re.search(
        r"^u_dut/(byp|ob_vec|mask|pos|c_pos|u_pos|u_valid|roving|pfix_active|rov_eff|alarm|ready|launch|g_st\[0\]\.u_st_i_)",
        name,
    ):
        return "ctrl", ""
    return "top_other", ""


def classify_row(row: dict) -> tuple[str, str]:
    cat = row.get("category", "")
    if row.get("class") == "unknown" or row.get("wd") == "50":
        return "ecc", "-"
    if cat in ("unused", "none", ""):
        return "unused", "-"
    if cat == "const":
        return "const", "-"
    if cat in ("iface", "iface_clock"):
        return "board", "-"
    objs = [tok.strip() for tok in row.get("objects", "").split(";") if tok.strip()]
    if not objs:
        return "unused", "-"
    groups, stages = set(), set()
    for o in objs:
        g, st = classify_obj(o)
        groups.add(g)
        if st:
            stages.add(int(st))
    real = groups - {"const", "board"}
    if not real:
        return "board", "-"
    for tok in re.split(r"[,+]", row.get("iters", "")):
        if tok.isdigit():
            stages.add(int(tok))
    it_str = "+".join(str(s) for s in sorted(stages)) if stages else "-"
    if len(real) == 1:
        return next(iter(real)), it_str
    if all(g.startswith("stage_") for g in real):
        return "stage_mixed", it_str
    return "mixed", it_str


def u_hash(seed: str, sem_n: str) -> tuple[float, str]:
    h = hashlib.sha256(f"{seed}:{sem_n}".encode("ascii")).digest()
    val = int.from_bytes(h[:8], "big") / float(1 << 64)
    return val, f"{val:.12f}"


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--bits", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--n", type=int, default=2000)
    ap.add_argument("--seed", default="rsr_v4p_v4_scout_v1")
    a = ap.parse_args()

    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    bits_path = Path(a.bits)

    by_pop = Counter()
    by_cat = Counter()
    by_group = Counter()
    excl_group = Counter()
    pool = []

    opener = gzip.open if bits_path.suffix == ".gz" else open
    with opener(bits_path, "rt", encoding="utf-8") as f:
        for r in csv.DictReader(f, delimiter="\t"):
            pop = r.get("population", "")
            by_pop[pop] += 1
            if pop != "dut_columns":
                continue
            cat = r.get("category", "")
            by_cat[cat] += 1
            grp, it = classify_row(r)
            by_group[grp] += 1
            if cat != "dut" or grp in ("ecc", "unused", "const", "board"):
                excl_group[grp] += 1
                continue
            sem_n = r["sem_n"].upper()
            uf, utxt = u_hash(a.seed, sem_n)
            pool.append((uf, sem_n, grp, it, r.get("class", ""), r.get("la", ""), r.get("wd", ""), r.get("bit", ""), utxt))

    pool.sort(key=lambda x: (x[0], x[1]))
    pick = pool[:a.n]

    t_path = out / f"v4p_v4_scout_{a.n}.tsv"
    cols = ["idx", "shot", "sem_n", "group", "iter", "class", "la", "wd", "bit", "u_uniform"]
    pick_grp = Counter()
    with open(t_path, "w", encoding="utf-8", newline="\n") as f:
        f.write("\t".join(cols) + "\n")
        for i, (_uf, sem_n, grp, it, cls, la, wd, bit, utxt) in enumerate(pick, 1):
            pick_grp[grp] += 1
            f.write("\t".join([str(i), f"v4p4_{i:05d}", sem_n, grp, it, cls, la, wd, bit, utxt]) + "\n")

    summary = {
        "bits_file": str(bits_path),
        "seed": a.seed,
        "by_population": dict(sorted(by_pop.items())),
        "dut_columns_total": by_pop["dut_columns"],
        "dut_columns_by_category": dict(sorted(by_cat.items())),
        "functional_pool_ebits": len(pool),
        "excluded_ebits": sum(excl_group.values()),
        "by_group": dict(sorted(by_group.items())),
        "excluded_by_group": dict(sorted(excl_group.items())),
        "scout_n": len(pick),
        "scout_by_group": dict(sorted(pick_grp.items())),
        "targets_sha256": hashlib.sha256(t_path.read_bytes()).hexdigest(),
    }
    (out / "v4p_v4_census_groups.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")

    print(
        f"V4P_V4_CENSUS dut_cols={by_pop['dut_columns']} routing_only={by_pop['dut_routing_only']} "
        f"functional_pool={len(pool)} excluded={sum(excl_group.values())}"
    )
    print("  by_cat:", " ".join(f"{k}={v}" for k, v in sorted(by_cat.items())))
    print("  by_group:", " ".join(f"{k}={v}" for k, v in sorted(by_group.items())))
    print(f"  scout_{a.n}:", " ".join(f"{k}={v}" for k, v in sorted(pick_grp.items())))
    print(f"  wrote {t_path} sha256={summary['targets_sha256'][:16]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

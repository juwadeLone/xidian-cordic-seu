#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Classify Unprotected multi-mode E-bits from census_bits.tsv.gz and draw deterministic 5,000 targets.

Exact same population & exclusion rules as u12 / RSR-v4P v4:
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
OUT_RE = re.compile(r"^u_dut/(u_out/|o_q0|o_q1|o_valid|q0_|q1_|val_)")
FOLD_RE = re.compile(r"^u_dut/(g_r0|x0|y0|z0|f0|v0|zq|x_in|y_in|z_s|i_x|i_y|i_z|i_valid|launch)")


def classify_obj(name: str) -> tuple[str, str]:
    if not name or name in ("<const0>", "<const1>", "GLOBAL_LOGIC0", "GLOBAL_LOGIC1"):
        return "const", ""
    if not name.startswith("u_dut/"):
        return "board", ""
    m = ST_RE.match(name)
    if m:
        st, sub = m.group(1), m.group(2)
        sl = sub.lower()
        if "_i_" not in sl and re.match(r"^q_(x|y|z|neg|v)(_reg)?(\[\d+\])?$", sl):
            return "stage_reg", st
        return "stage_add", st
    if OUT_RE.match(name):
        return "output", ""
    if FOLD_RE.match(name):
        return "fold", ""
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
    ap.add_argument("--mode", required=True)
    ap.add_argument("--bits", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--n", type=int, default=5000)
    a = ap.parse_args()

    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    bits_path = Path(a.bits)
    raw = gzip.open(bits_path, "rb").read() if bits_path.suffix == ".gz" else bits_path.read_bytes()
    bits_sha = hashlib.sha256(raw).hexdigest()
    seed = hashlib.sha256(f"modes_board unp targets v1|{a.mode.upper()}|{bits_sha}".encode()).hexdigest()

    by_pop, by_cat, by_group, excl_group = Counter(), Counter(), Counter(), Counter()
    unused_lut_init_excluded = 0
    pool = []
    lines = raw.decode("utf-8").splitlines()
    for r in csv.DictReader(lines, delimiter="\t"):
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
            if cat == "unused" and r.get("class") == "lut_init":
                unused_lut_init_excluded += 1
            continue
        sem_n = r["sem_n"].upper()
        uf, utxt = u_hash(seed, sem_n)
        pool.append((uf, sem_n, grp, it, r.get("class", ""), r.get("la", ""), r.get("wd", ""), r.get("bit", ""), utxt))

    pool.sort(key=lambda x: (x[0], x[1]))
    pick = pool[:a.n]
    prefix = f"unp{a.mode.lower()}a"
    t_path = out / f"targets_{a.n}.tsv"
    cols = ["idx", "shot", "sem_n", "group", "subclass", "stage", "iter", "class", "la", "wd", "bit", "u_uniform"]
    pick_grp = Counter()
    with open(t_path, "w", encoding="utf-8", newline="\n") as f:
        f.write("\t".join(cols) + "\n")
        for i, (_uf, sem_n, grp, it, cls, la, wd, bit, utxt) in enumerate(pick, 1):
            pick_grp[grp] += 1
            f.write("\t".join([str(i), f"{prefix}_{i:05d}", sem_n, grp, f"{cls}.{grp}", it, it, cls, la, wd, bit, utxt]) + "\n")

    summary = {
        "mode": a.mode.upper(),
        "arch": "Unp",
        "bits_file": str(bits_path),
        "bits_content_sha256": bits_sha,
        "seed": seed,
        "by_population": dict(sorted(by_pop.items())),
        "dut_columns_total": by_pop["dut_columns"],
        "dut_columns_by_category": dict(sorted(by_cat.items())),
        "functional_pool_ebits": len(pool),
        "excluded_ebits": sum(excl_group.values()),
        "unused_lut_init_excluded": unused_lut_init_excluded,
        "by_group": dict(sorted(by_group.items())),
        "excluded_by_group": dict(sorted(excl_group.items())),
        "n_targets": len(pick),
        "targets_by_group": dict(sorted(pick_grp.items())),
        "targets_sha256": hashlib.sha256(t_path.read_bytes()).hexdigest(),
    }
    (out / "census_summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print(f"UNP_CENSUS {a.mode} dut_cols={by_pop['dut_columns']} functional_pool={len(pool)} "
          f"excluded={sum(excl_group.values())} n_targets={len(pick)} sha={summary['targets_sha256'][:16]}")
    print("  by_group:", " ".join(f"{k}={v}" for k, v in sorted(by_group.items())))
    return 0


if __name__ == "__main__":
    sys.exit(main())

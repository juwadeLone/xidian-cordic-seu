#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Classify TMR-D multi-mode E-bits from census_bits.tsv.gz and draw deterministic 5,000 targets.

Exact same methodology as Tc2-D (subclasses_tc2d.py + tc2d_phase_a_targets.py):
  - Excludes observer plane `tmr_diag` (objects under u_dut/u_obs/ & observer-only PIPs),
    `board` (iface / iface_clock / const / unused / ecc), and X1Y6 constant-net bits.
  - Population = all functional DUT bits in {tmr_a, tmr_b, tmr_c, tmr_vot, shared}.
  - Assigns plane, subclass (distinguishing stage_xy/stage_z/stage_flags/stage_mixed vs voter vs round vs fold),
    stage key (F, 0..12, out, -), and map_bnd (F->0, k->k+1) so Phase B 7-cell stratification
    (X-TT, X-TN, C-TT, V, D-TT, D-TN, NN) matches Tc2-D 100%!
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

DOMS = ("tmr_a", "tmr_b", "tmr_c")
DOM_BY_IDX = {"0": "tmr_a", "1": "tmr_b", "2": "tmr_c"}

OBS_RE = re.compile(r"^u_dut/u_obs(/|$)")
ST_RE = re.compile(r"^u_dut/gen_dom\[(\d)\]\.gen_st\[(\d+)\]\.u_st/(.+)$")
V0_RE = re.compile(r"^u_dut/gen_dom\[(\d)\]\.(?:g_v0t|g_v0[a-z0-9_]*)\.u_vot(/|$)")
VM_RE = re.compile(r"^u_dut/gen_dom\[(\d)\]\.gen_votm?\[(\d+)\]\.(?:g_vmt|g_vt|g_v[a-z0-9_]*)\.u_vot(/|$)")
V12_RE = re.compile(r"^u_dut/gen_dom\[(\d)\]\.(?:g_v12t|g_v12[a-z0-9_]*)\.u_vot(/|$)")
RND_RE = re.compile(r"^u_dut/gen_dom\[(\d)\]\.u_round(/|$)")
PRE_RE = re.compile(r"^u_dut/gen_dom\[(\d)\]\.(?:u_pre|g_r0t|g_r0[a-z0-9_]*)([/.]|$)")
DOM_ANY_RE = re.compile(r"^u_dut/gen_dom\[(\d)\]\.")
VOUT_RE = re.compile(r"^u_dut/u_vot_out(/|$)")
BND_NET_RE = re.compile(r"^u_dut/(Xb|Yb|Zb|Nb|Vb)\[(\d)\]\[(\d+)\]")
VOT_NET_RE = re.compile(r"^u_dut/(vx|vy|vz|vn|vv)\[(\d)\]\[(\d+)\]")
CAND_NET_RE = re.compile(r"^u_dut/cand\[(\d)\]")
R0C_NET_RE = re.compile(r"^u_dut/R0C\[(\d)\]")
SHARED_OUT_RE = re.compile(r"^u_dut/(?:q0_r|g_oq1\.q1_r|valid_q|om|o_q0|o_q1|o_valid|i_x|i_y|i_z|i_valid|ce|rst|clk|g_obs_bus)")


def classify_obj(name: str):
    """Returns (plane, cat, stage_key) for one netlist object. Raises on unrecognised u_dut/* object."""
    if not name or name in ("<const0>", "<const1>", "GLOBAL_LOGIC0", "GLOBAL_LOGIC1") \
            or name.endswith(("/<const0>", "/<const1>")):
        return "const", "const", ""
    if not name.startswith("u_dut/"):
        return "board", "ctrl_io", ""
    if OBS_RE.match(name):
        return "tmr_diag", "obs", ""
    m = ST_RE.match(name)
    if m:
        d, k, sub = DOM_BY_IDX[m.group(1)], m.group(2), m.group(3).lower()
        if any(tok in sub for tok in ("_z", "z_", "q_z", "d_z", "alpha")):
            cat = "stage_z"
        elif any(tok in sub for tok in ("_neg", "q_neg", "_v", "q_v", "d_v")):
            cat = "stage_flags"
        else:
            cat = "stage_xy"
        return d, cat, k
    m = V0_RE.match(name)
    if m:
        return DOM_BY_IDX[m.group(1)], "voter", "0"
    m = VM_RE.match(name)
    if m:
        return DOM_BY_IDX[m.group(1)], "voter", m.group(2)
    m = V12_RE.match(name)
    if m:
        return DOM_BY_IDX[m.group(1)], "voter", "12"
    m = RND_RE.match(name)
    if m:
        return DOM_BY_IDX[m.group(1)], "round", "12"
    m = PRE_RE.match(name)
    if m:
        return DOM_BY_IDX[m.group(1)], "fold", "F"
    m = BND_NET_RE.match(name)
    if m:
        fld, di, bj = m.group(1), m.group(2), int(m.group(3))
        d = DOM_BY_IDX[di]
        if bj == 0:
            return d, "fold", "F"
        cat = "stage_z" if fld == "Zb" else ("stage_flags" if fld in ("Nb", "Vb") else "stage_xy")
        return d, cat, str(bj - 1)
    m = VOT_NET_RE.match(name)
    if m:
        di, bj = m.group(2), m.group(3)
        return DOM_BY_IDX[di], "voter", bj
    m = CAND_NET_RE.match(name)
    if m:
        return DOM_BY_IDX[m.group(1)], "round", "12"
    m = R0C_NET_RE.match(name)
    if m:
        return DOM_BY_IDX[m.group(1)], "fold", "F"
    if VOUT_RE.match(name):
        return "tmr_vot", "voter", "out"
    if SHARED_OUT_RE.match(name):
        return "shared", "output", "out"
    raise ValueError(f"Unrecognised u_dut object in TMR-D census (refusing silent fallback): {name!r}")


def map_bnd(plane: str, stage: str) -> str:
    if plane in ("shared", "tmr_vot") or stage in ("-", "out", ""):
        return "-"
    out = set()
    for it in stage.split("+"):
        if it == "F":
            out.add(0)
        elif it.isdigit() and 0 <= int(it) <= 12:
            out.add(int(it) + 1)
    return ",".join(str(b) for b in sorted(out)) if out else "-"


def classify_row(row: dict):
    cat_raw = row.get("category", "")
    cls = row.get("class", "")
    if cls == "unknown" or row.get("wd") == "50":
        return "board", "board.unknown.ecc", "-", "-"
    if cat_raw in ("unused", "none", ""):
        return "board", f"board.{cls}.unused", "-", "-"
    if cat_raw == "const":
        return "board", f"board.{cls}.const", "-", "-"
    if cat_raw in ("iface", "iface_clock"):
        return "board", f"board.{cls}.ctrl_io", "-", "-"

    objs = [tok.strip() for tok in row.get("objects", "").split(";") if tok.strip()]
    if not objs:
        return "board", f"board.{cls}.unused", "-", "-"

    planes, cats, stages = set(), set(), set()
    for o in objs:
        pl, ct, st = classify_obj(o)
        if pl in ("const", "board"):
            continue
        planes.add(pl)
        cats.add(ct)
        if st:
            stages.add(st)

    # Drop tmr_diag when mixed with non-diag objects (exact subclasses_tc2d.py rule)
    if planes == {"tmr_diag"}:
        return "tmr_diag", f"tmr_diag.{cls}.obs", "-", "-"
    non_diag = planes - {"tmr_diag"}
    if not non_diag:
        return "board", f"board.{cls}.ctrl_io", "-", "-"

    # Determine plane: single domain, tmr_vot, or shared
    if len(non_diag) == 1:
        plane = next(iter(non_diag))
    elif "shared" in non_diag or len(non_diag & set(DOMS)) > 1:
        plane = "shared"
    elif "tmr_vot" in non_diag:
        plane = "tmr_vot"
    else:
        plane = "shared"

    cats_real = cats - {"obs", "const", "ctrl_io"}
    if len(cats_real) == 1:
        cat = next(iter(cats_real))
    elif cats_real and all(c.startswith("stage_") for c in cats_real):
        cat = "stage_mixed"
    elif "voter" in cats_real and len(cats_real) == 1:
        cat = "voter"
    else:
        cat = "mixed"

    stg_clean = sorted((s for s in stages if s not in ("", "out")),
                       key=lambda x: (-1 if x == "F" else int(x)))
    if stg_clean:
        stg_str = "+".join(stg_clean)
    elif "out" in stages:
        stg_str = "out"
    else:
        stg_str = "-"

    subclass = f"{plane}.{cls}.{cat}"
    mb = map_bnd(plane, stg_str)
    return plane, subclass, stg_str, mb


def u_hash(seed: str, sem_n: str) -> tuple[float, str]:
    h = hashlib.sha256(f"{seed}:{sem_n}".encode("ascii")).digest()
    val = int.from_bytes(h[:8], "big") / float(1 << 64)
    return val, f"{val:.12f}"


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--mode", required=True)
    ap.add_argument("--bits", required=True)
    ap.add_argument("--exclude", default="")
    ap.add_argument("--out", required=True)
    ap.add_argument("--n", type=int, default=5000)
    a = ap.parse_args()

    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    bits_path = Path(a.bits)
    raw = gzip.open(bits_path, "rb").read() if bits_path.suffix == ".gz" else bits_path.read_bytes()
    bits_sha = hashlib.sha256(raw).hexdigest()
    seed = hashlib.sha256(f"modes_board tmrd targets v1|{a.mode.upper()}|{bits_sha}".encode()).hexdigest()

    excl_sems = set()
    if a.exclude and Path(a.exclude).exists():
        for ln in Path(a.exclude).read_text(encoding="utf-8").splitlines()[1:]:
            if ln.strip():
                excl_sems.add(ln.split("\t")[0].upper())

    by_pop, by_plane, by_sub = Counter(), Counter(), Counter()
    excl_cnt = 0
    pool = []
    lines = raw.decode("utf-8").splitlines()
    for r in csv.DictReader(lines, delimiter="\t"):
        pop = r.get("population", "")
        by_pop[pop] += 1
        if pop != "dut_columns":
            continue
        sem_n = r["sem_n"].upper()
        plane, subclass, stg, mb = classify_row(r)
        by_plane[plane] += 1
        by_sub[subclass] += 1
        if plane not in ("tmr_a", "tmr_b", "tmr_c", "tmr_vot", "shared"):
            continue
        if sem_n in excl_sems:
            excl_cnt += 1
            continue
        uf, utxt = u_hash(seed, sem_n)
        pool.append((uf, sem_n, plane, subclass, r.get("class", ""), stg, mb, r.get("la", ""), r.get("wd", ""), r.get("bit", ""), utxt))

    pool.sort(key=lambda x: (x[0], x[1]))
    pick = pool[:a.n]
    prefix = f"tmr{a.mode.lower()}a"
    t_path = out / f"targets_{a.n}.tsv"
    cols = ["idx", "shot", "sem_n", "plane", "subclass", "class", "stage", "map_bnd", "la", "wd", "bit", "u_uniform"]
    pick_plane = Counter()
    with open(t_path, "w", encoding="utf-8", newline="\n") as f:
        f.write("\t".join(cols) + "\n")
        for i, (_uf, sem_n, plane, subclass, cls, stg, mb, la, wd, bit, utxt) in enumerate(pick, 1):
            pick_plane[plane] += 1
            f.write("\t".join([str(i), f"{prefix}_{i:05d}", sem_n, plane, subclass, cls, stg, mb, la, wd, bit, utxt]) + "\n")

    summary = {
        "mode": a.mode.upper(),
        "arch": "TMR-D",
        "bits_file": str(bits_path),
        "bits_content_sha256": bits_sha,
        "seed": seed,
        "exclude_file": a.exclude,
        "exclude_list_size": len(excl_sems),
        "excluded_x1y6_const_hits": excl_cnt,
        "by_population": dict(sorted(by_pop.items())),
        "by_plane": dict(sorted(by_plane.items())),
        "functional_pool_ebits": len(pool),
        "n_targets": len(pick),
        "targets_by_plane": dict(sorted(pick_plane.items())),
        "targets_sha256": hashlib.sha256(t_path.read_bytes()).hexdigest(),
    }
    (out / "census_summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print(f"TMRD_CENSUS {a.mode} dut_cols={by_pop['dut_columns']} functional_pool={len(pool)} "
          f"by_plane={dict(sorted(by_plane.items()))} n_targets={len(pick)} sha={summary['targets_sha256'][:16]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

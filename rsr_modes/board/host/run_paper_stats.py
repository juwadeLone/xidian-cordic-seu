#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Committed driver for ledger -> paper statistics JSON.

This is the reproducible entry point for the calculations in
modes_stats_paper.py (TASK_fix2 mechanical item; previously the per-mode
*_paper_stats.json files were produced by ad-hoc host commands).  It deliberately
takes the ledger and population inputs as explicit paths rather than deriving
them from a campaign directory, so exactly the same command can be audited and
replayed.

Examples:
  run_paper_stats.py --mode CV --arch rsr \
    --census-summary work/CV/census_rsr/targets/census_summary.json \
    --shots-a work/CV/phase_a_rsr/shots.jsonl \
    --pairs work/CV/phase_b_rsr/pairs/phase_b_pairs.tsv \
    --shots-b work/CV/phase_b_rsr/run/trials.jsonl \
    --stim-meta work/stim/CV/cv_meta.json \
    --output out/cv_rsr_stats_x.json

  run_paper_stats.py --mode CV --arch tmrd \
    --census-summary work/CV/census_tmrd/targets/census_summary.json \
    --shots-a work/CV/phase_a_tmrd/shots.jsonl \
    --pairs work/CV/phase_b_tmrd/pairs/phase_b_pairs.tsv \
    --shots-b work/CV/phase_b_tmrd/run/trials.jsonl \
    --output out/cv_tmrd_stats_new.json

Population precedence: --n-pop, then functional_pool_ebits in --census-summary.
The output JSON keeps the analyze_* result keys at top level and adds input
paths/SHA-256 plus the code commit under `inputs` / `code_commit`.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import modes_stats_paper as SP  # noqa: E402


def sha256_file(p: Path) -> str:
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for blk in iter(lambda: f.read(1 << 20), b""):
            h.update(blk)
    return h.hexdigest()


def input_info(label: str, path: Path | None, required: bool = True) -> dict | None:
    if path is None:
        if required:
            raise SystemExit(f"missing required input --{label.replace('_', '-')}")
        return None
    p = Path(path)
    if not p.is_file():
        raise SystemExit(f"input {label} not found: {p}")
    return {"path": str(p), "sha256": sha256_file(p), "bytes": p.stat().st_size}


def population_from_summary(path: Path) -> int:
    d = json.loads(path.read_text(encoding="utf-8"))
    for key in ("functional_pool_ebits", "n_pop"):
        if key in d:
            return int(d[key])
    raise SystemExit(f"census summary has no functional_pool_ebits/n_pop: {path}")


def git_commit() -> str:
    repo = Path(__file__).resolve().parents[3]
    try:
        r = subprocess.run(["git", "-C", str(repo), "rev-parse", "HEAD"],
                           capture_output=True, text=True, timeout=5)
        if r.returncode == 0:
            return r.stdout.strip()
    except Exception:
        pass
    return "unknown"


def load_d_tail(path: Path) -> dict[int, int]:
    d = json.loads(path.read_text(encoding="utf-8"))
    if "D_tail" not in d:
        raise SystemExit(f"stim meta has no D_tail: {path}")
    return {int(k): int(v) for k, v in d["D_tail"].items()}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--mode", required=True, help="mode name (CV/LR/LV/HR/HV/CR)")
    ap.add_argument("--arch", required=True, choices=("unp", "tmrd", "rsr"), help="architecture to analyze")
    ap.add_argument("--n-pop", type=int, default=0, help="population size override")
    ap.add_argument("--census-summary", default="", help="target-generation census_summary.json containing functional_pool_ebits")
    ap.add_argument("--shots-a", required=True, help="phase-A shots.jsonl(.gz)")
    ap.add_argument("--pairs", default="", help="phase-B pairs TSV (optional but required for phase-B statistics)")
    ap.add_argument("--shots-b", default="", help="phase-B trials/shots jsonl(.gz)")
    ap.add_argument("--stim-meta", default="", help="mode stim meta JSON (required for RSR D_tail)")
    ap.add_argument("--boot", type=int, default=10000, help="bootstrap repetitions for phase-B CIs")
    ap.add_argument("--seed", type=int, default=20261207, help="bootstrap RNG seed")
    ap.add_argument("--output", required=True, help="output JSON path")
    a = ap.parse_args()

    mode = a.mode.upper()
    shots_a = Path(a.shots_a)
    pairs = Path(a.pairs) if a.pairs else None
    shots_b = Path(a.shots_b) if a.shots_b else None
    csum = Path(a.census_summary) if a.census_summary else None
    stim_meta = Path(a.stim_meta) if a.stim_meta else None

    inputs = {
        "shots_a": input_info("shots_a", shots_a),
        "pairs": input_info("pairs", pairs, required=False),
        "shots_b": input_info("shots_b", shots_b, required=False),
        "census_summary": input_info("census_summary", csum, required=False),
        "stim_meta": input_info("stim_meta", stim_meta, required=False),
    }
    inputs = {k: v for k, v in inputs.items() if v is not None}

    if a.n_pop > 0:
        n_pop = int(a.n_pop)
        pop_source = "--n-pop"
    elif csum is not None:
        n_pop = population_from_summary(csum)
        pop_source = "census_summary:functional_pool_ebits"
    else:
        raise SystemExit("population missing: pass --n-pop or --census-summary")

    if a.arch == "unp":
        stats = SP.analyze_unp(shots_a, n_pop=n_pop)
    elif a.arch == "tmrd":
        stats = SP.analyze_tmr(shots_a, n_pop=n_pop, pairs_tsv=pairs, shots_b_path=shots_b,
                               boot=a.boot, seed=a.seed)
    else:
        if stim_meta is None:
            raise SystemExit("RSR requires --stim-meta for D_tail")
        d_tail = load_d_tail(stim_meta)
        stats = SP.analyze_rsr(shots_a, n_pop=n_pop, d_tail=d_tail,
                               pairs_tsv=pairs, shots_b_path=shots_b,
                               boot=a.boot, seed=a.seed)

    out = {
        "mode": mode,
        "utc": datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z"),
        "code_commit": git_commit(),
        "population_source": pop_source,
        "bootstrap": {"repetitions": a.boot, "seed": a.seed},
        "inputs": inputs,
    }
    out.update(stats)

    op = Path(a.output)
    op.parent.mkdir(parents=True, exist_ok=True)
    op.write_text(json.dumps(out, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(f"PAPER_STATS {mode} {a.arch} wrote {op} n_pop={n_pop} q={stats.get('q')}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

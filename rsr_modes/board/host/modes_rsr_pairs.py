#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Deterministic Phase B 800-pair stratified sampler for multi-mode RSR campaigns.

Exact apples-to-apples methodology with RSR-v4P v4 (board_v4/host/v4p_v4_phase_b_pairs.py +
paper Table V 800-pair quotas + upfront Clause (i) filtering):
  - Pool P: Phase A shots whose FINAL label (after BOTH Clause (i) and Clause (ii)!) is in {N, T, A}
  - Cells (first rule matching unordered pair {x, y}):
      AA      ( 25): both A
      AT      ( 90): one A, one T
      AN      ( 65): one A, one N
      TT-near (140): both T with min |s1 - s2| <= 2
      TT-far  (130): both T otherwise
      TN      (175): one T, one N
      NN      (175): both N
  - Exact natural-pair weights w_c over all ordered distinct-bit, distinct-frame pairs in P
  - Bit usage cap = 3 across all cells; no two bits from the same CRAM frame paired.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import random
import sys
from collections import Counter, defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import modes_stats_paper as SP  # noqa: E402

CAP = 3
NEAR = 2
CELLS = (
    ("AA", 25),
    ("AT", 90),
    ("AN", 65),
    ("TT-near", 140),
    ("TT-far", 130),
    ("TN", 175),
    ("NN", 175),
)
SMALL = ("AA", "TT-near")
PAIR_COLS = (
    "run", "pair", "cell", "first_sem_n", "second_sem_n",
    "first_s_shot", "second_s_shot", "first_group", "second_group",
    "first_iter", "second_iter", "first_label", "second_label",
    "first_frame", "second_frame",
)


def frame_of(sem_n: str) -> int:
    return (int(sem_n, 16) >> 12) & 0x1FFFF


class Bit:
    __slots__ = ("i", "shot", "sem_n", "frame", "group", "iter", "label", "keys", "tkey")

    def __init__(self, i: int, r: dict, label_key: str = "final_label"):
        self.i = i
        self.shot = r["shot"]
        self.sem_n = r["sem_n"].upper()
        self.frame = frame_of(self.sem_n)
        self.group = r.get("group", "-")
        self.iter = r.get("iter", "-")
        self.label = r[label_key]
        self.keys = (frozenset(int(x) for x in self.iter.split("+") if x.isdigit())
                     if self.iter not in ("-", "") else frozenset())
        self.tkey = (self.label, tuple(sorted(self.keys)))


def cell_of(x: Bit, y: Bit) -> str:
    lx, ly = x.label, y.label
    if lx == "A" and ly == "A":
        return "AA"
    if {lx, ly} == {"A", "T"}:
        return "AT"
    if {lx, ly} == {"A", "N"}:
        return "AN"
    if lx == "T" and ly == "T":
        if x.keys and y.keys and any(abs(a - b) <= NEAR for a in x.keys for b in y.keys):
            return "TT-near"
        return "TT-far"
    if {lx, ly} == {"T", "N"}:
        return "TN"
    return "NN"


def natural_weights(bits):
    by_type = defaultdict(list)
    for b in bits:
        by_type[b.tkey].append(b)
    n = {t: len(v) for t, v in by_type.items()}
    rep = {t: v[0] for t, v in by_type.items()}
    per_frame = defaultdict(Counter)
    for b in bits:
        per_frame[b.frame][b.tkey] += 1
    same = Counter()
    for c in per_frame.values():
        it = list(c.items())
        for ta, ma in it:
            for tb, mb in it:
                same[(ta, tb)] += ma * mb
    w = Counter()
    types = sorted(n)
    for ta in types:
        for tb in types:
            k = n[ta] * n[tb] - same[(ta, tb)]
            if k:
                w[cell_of(rep[ta], rep[tb])] += k
    return w, sum(w.values())


def rng_for(seed: str, name: str) -> random.Random:
    return random.Random(int(hashlib.sha256(f"{seed}:{name}".encode()).hexdigest()[:16], 16))


def draw_pairs(bits, seed: str, prefix: str = "rsrhvb"):
    uses = Counter()
    picked = set()
    all_pairs = []
    by_lbl = defaultdict(list)
    for b in bits:
        by_lbl[b.label].append(b)

    for cell, quota in CELLS:
        rng = rng_for(seed, cell)
        got = 0
        if cell in SMALL:
            sub = by_lbl["A"] if cell == "AA" else by_lbl["T"]
            cands = []
            for i in range(len(sub)):
                for j in range(i + 1, len(sub)):
                    a, b = sub[i], sub[j]
                    if a.frame == b.frame:
                        continue
                    if cell_of(a, b) == cell:
                        key = (a.i, b.i) if a.i < b.i else (b.i, a.i)
                        cands.append(key)
            cands.sort()
            rng.shuffle(cands)
            for i, j in cands:
                if got >= quota:
                    break
                if (i, j) in picked or uses[i] >= CAP or uses[j] >= CAP:
                    continue
                picked.add((i, j))
                uses[i] += 1
                uses[j] += 1
                first, second = (i, j) if rng.random() < 0.5 else (j, i)
                all_pairs.append((cell, first, second))
                got += 1
        else:
            la, lb = {
                "AT": ("A", "T"),
                "AN": ("A", "N"),
                "TT-far": ("T", "T"),
                "TN": ("T", "N"),
                "NN": ("N", "N"),
            }[cell]
            pa, pb = by_lbl[la], by_lbl[lb]
            if pa and pb:
                tries = 0
                while got < quota and tries < 500_000:
                    tries += 1
                    a = rng.choice(pa)
                    b = rng.choice(pb)
                    if a.i == b.i or a.frame == b.frame:
                        continue
                    key = (a.i, b.i) if a.i < b.i else (b.i, a.i)
                    if key in picked or uses[a.i] >= CAP or uses[b.i] >= CAP:
                        continue
                    if cell_of(bits[key[0]], bits[key[1]]) != cell:
                        continue
                    picked.add(key)
                    uses[a.i] += 1
                    uses[b.i] += 1
                    first, second = (a.i, b.i) if rng.random() < 0.5 else (b.i, a.i)
                    all_pairs.append((cell, first, second))
                    got += 1
        print(f"RSR_PAIRS cell {cell:7s} got={got}/{quota}")

    rng_ord = rng_for(seed, "order")
    rng_ord.shuffle(all_pairs)
    rows = []
    for idx, (cell, fi, si) in enumerate(all_pairs, 1):
        a, b = bits[fi], bits[si]
        rows.append({
            "run": str(idx),
            "pair": f"{prefix}_{idx:03d}",
            "cell": cell,
            "first_sem_n": a.sem_n,
            "second_sem_n": b.sem_n,
            "first_s_shot": a.shot,
            "second_s_shot": b.shot,
            "first_group": a.group,
            "second_group": b.group,
            "first_iter": a.iter,
            "second_iter": b.iter,
            "first_label": a.label,
            "second_label": b.label,
            "first_frame": f"{a.frame:05x}",
            "second_frame": f"{b.frame:05x}",
        })
    return rows, uses


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--shots-a", required=True)
    ap.add_argument("--out-dir", required=True)
    ap.add_argument("--seed", default="20261207")
    ap.add_argument("--prefix", required=True)
    args = ap.parse_args()

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    recs = [json.loads(ln) for ln in Path(args.shots_a).read_text(encoding="utf-8").splitlines() if ln.strip()]

    pool = []
    dropped_ci = 0
    for r in recs:
        fl, ci, _ = SP.rsr_final_label(r)
        if fl != r.get("label"):
            dropped_ci += 1
        if fl in ("N", "T", "A"):
            pool.append(dict(r, final_label=fl))

    bits = [Bit(i, r, label_key="final_label") for i, r in enumerate(pool)]
    w, tot = natural_weights(bits)
    print(f"RSR_PAIRS pool={len(bits)} dropped_clause_i={dropped_ci} total_natural_pairs={tot}")
    for cell, _ in CELLS:
        print(f"  w[{cell:7s}] = {w[cell]/tot:.8f} ({w[cell]})")

    rows, uses = draw_pairs(bits, args.seed, prefix=args.prefix)
    p_tsv = out_dir / "phase_b_pairs.tsv"
    with p_tsv.open("w", encoding="utf-8") as f:
        f.write("\t".join(PAIR_COLS) + "\n")
        for r in rows:
            f.write("\t".join(r[c] for c in PAIR_COLS) + "\n")

    meta = {
        "seed": args.seed,
        "pool_size": len(bits),
        "dropped_clause_i_singles": dropped_ci,
        "total_natural_pairs": tot,
        "weights": {c: w[c] / tot for c, _ in CELLS},
        "n_pairs": len(rows),
        "by_cell": dict(Counter(r["cell"] for r in rows)),
    }
    (out_dir / "phase_b_pairs_meta.json").write_text(json.dumps(meta, indent=2) + "\n", encoding="utf-8")
    print(f"RSR_PAIRS done ok n={len(rows)} out={p_tsv}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

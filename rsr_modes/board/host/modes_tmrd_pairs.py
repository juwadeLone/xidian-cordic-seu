#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Deterministic Phase B 800-pair stratified sampler for multi-mode TMR-D campaigns.

Exact apples-to-apples methodology with Tc2-D (analysis/multifault/tc2d_phase_b_pairs.py):
  - Pool P: Phase A shots whose label is N or T (F and U excluded)
  - Cells (first rule matching unordered pair {x, y}):
      X-TT  (350): both domain bits, different domains, stage keys intersect, both T
      X-TN  ( 50): both domain bits, different domains, stage keys intersect, one T & one N
      C-TT  ( 50): both domain bits, same domain, stage keys intersect, both T
      V     (100): domain stage T bit with key k and domain voter N bit with key k+1
      D-TT  (100): otherwise both T
      D-TN  (100): otherwise one T and one N
      NN    ( 50): both N
  - Exact natural-pair weights w_c over all ordered distinct-bit, distinct-frame pairs in P
  - Bit usage cap = 3 across all cells; two bits in the same CRAM frame are never paired.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import random
import sys
from collections import Counter, defaultdict
from pathlib import Path

DOMS = ("tmr_a", "tmr_b", "tmr_c")
CAP = 3
CELLS = (
    ("X-TT", 350),
    ("X-TN", 50),
    ("C-TT", 50),
    ("V", 100),
    ("D-TT", 100),
    ("D-TN", 100),
    ("NN", 50),
)
SMALL = ("X-TT", "X-TN", "C-TT", "V")
PAIR_COLS = (
    "run", "pair", "cell", "first_sem_n", "second_sem_n",
    "first_a_shot", "second_a_shot", "first_plane", "second_plane",
    "first_stage", "second_stage", "first_label", "second_label",
    "first_map_bnd", "second_map_bnd", "first_a_flags", "second_a_flags",
    "first_frame", "second_frame", "same_bnd",
)


def frame_of(sem_n: str) -> int:
    return (int(sem_n, 16) >> 12) & 0x1FFFF


def parse_iter(plane: str, stage: str):
    if stage in ("-", "out", "") or plane in ("shared", "tmr_vot"):
        return frozenset(), frozenset()
    parts = stage.split("+")
    if plane in DOMS:
        keys = []
        for k in parts:
            if k == "F" or (k.isdigit() and 0 <= int(k) <= 12):
                keys.append(k)
        return frozenset(keys), frozenset()
    return frozenset(), frozenset()


def cat_of(bit) -> str:
    return bit.subclass.split(".")[-1]


def is_stage_bit(bit) -> bool:
    return bit.plane in DOMS and cat_of(bit) in ("stage_xy", "stage_z", "stage_flags", "stage_mixed", "stage")


def is_domain_voter_bit(bit) -> bool:
    return bit.plane in DOMS and cat_of(bit) == "voter"


class Bit:
    __slots__ = ("i", "a_shot", "sem_n", "frame", "plane", "subclass", "stage",
                 "map_bnd", "label", "a_flags", "keys", "vidx", "bnd", "tkey")

    def __init__(self, i: int, r: dict):
        self.i = i
        self.a_shot = r["shot"]
        self.sem_n = r["sem_n"].upper()
        self.plane = r["plane"]
        self.subclass = r["subclass"]
        self.stage = r["stage"]
        self.map_bnd = r.get("map_bnd", "-")
        self.label = r["label"]
        self.a_flags = r.get("flags", "0000")
        self.frame = frame_of(self.sem_n)
        self.keys, self.vidx = parse_iter(self.plane, self.stage)
        self.bnd = (frozenset(int(b) for b in self.map_bnd.split(",") if b.isdigit())
                    if self.map_bnd not in ("-", "") else frozenset())
        self.tkey = (self.plane, cat_of(self), tuple(sorted(self.keys)),
                     tuple(sorted(self.bnd)), self.label)


def cell_of(x: Bit, y: Bit) -> str:
    lx, ly = x.label, y.label
    if x.plane in DOMS and y.plane in DOMS and (x.keys & y.keys):
        if x.plane != y.plane:
            if lx == "T" and ly == "T":
                return "X-TT"
            if {lx, ly} == {"T", "N"}:
                return "X-TN"
        elif lx == "T" and ly == "T":
            return "C-TT"
    for a, b in ((x, y), (y, x)):
        if is_stage_bit(a) and a.label == "T" and is_domain_voter_bit(b) and b.label == "N":
            need = {int(k) + 1 for k in a.keys if k.isdigit()}
            if "F" in a.keys:
                need.add(0)
            if any(str(v) in b.keys for v in need):
                return "V"
    if lx == "T" and ly == "T":
        return "D-TT"
    if lx == "N" and ly == "N":
        return "NN"
    return "D-TN"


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


def small_candidates(bits, cell: str):
    seen = set()
    out = []
    if cell in ("X-TT", "X-TN", "C-TT"):
        g = defaultdict(list)
        for b in bits:
            if b.plane in DOMS:
                for k in b.keys:
                    g[k].append(b)
        for grp in g.values():
            for i in range(len(grp)):
                for j in range(i + 1, len(grp)):
                    a, b = (grp[i], grp[j]) if grp[i].i < grp[j].i else (grp[j], grp[i])
                    key = (a.i, b.i)
                    if key in seen or a.frame == b.frame:
                        continue
                    if cell_of(a, b) == cell:
                        seen.add(key)
                        out.append(key)
    elif cell == "V":
        dom = defaultdict(list)
        vot = defaultdict(list)
        for b in bits:
            if is_stage_bit(b) and b.label == "T":
                for k in b.keys:
                    if k.isdigit():
                        dom[int(k) + 1].append(b)
                    elif k == "F":
                        dom[0].append(b)
            elif is_domain_voter_bit(b) and b.label == "N":
                for k in b.keys:
                    if k.isdigit():
                        vot[int(k)].append(b)
        for bk, dlist in dom.items():
            for a in dlist:
                for b in vot.get(bk, ()):
                    if a.i == b.i or a.frame == b.frame:
                        continue
                    key = (a.i, b.i) if a.i < b.i else (b.i, a.i)
                    if key not in seen and cell_of(bits[key[0]], bits[key[1]]) == "V":
                        seen.add(key)
                        out.append(key)
    out.sort()
    return out


def draw_pairs(bits, seed: str, prefix: str = "tmrb"):
    uses = Counter()
    picked = set()
    all_pairs = []
    for cell, quota in CELLS:
        rng = rng_for(seed, cell)
        got = 0
        if cell in SMALL:
            cands = small_candidates(bits, cell)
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
            t_bits = [b for b in bits if b.label == "T"]
            n_bits = [b for b in bits if b.label == "N"]
            pool_a = t_bits if cell in ("D-TT", "D-TN") else n_bits
            pool_b = t_bits if cell == "D-TT" else n_bits
            tries = 0
            while got < quota and tries < 500_000:
                tries += 1
                a = rng.choice(pool_a)
                b = rng.choice(pool_b)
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
        print(f"TMR_PAIRS cell {cell:5s} got={got}/{quota}")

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
            "first_a_shot": a.a_shot,
            "second_a_shot": b.a_shot,
            "first_plane": a.plane,
            "second_plane": b.plane,
            "first_stage": a.stage,
            "second_stage": b.stage,
            "first_label": a.label,
            "second_label": b.label,
            "first_map_bnd": a.map_bnd,
            "second_map_bnd": b.map_bnd,
            "first_a_flags": a.a_flags,
            "second_a_flags": b.a_flags,
            "first_frame": f"{a.frame:05x}",
            "second_frame": f"{b.frame:05x}",
            "same_bnd": "1" if (a.bnd & b.bnd) else "0",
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
    pool = [r for r in recs if r.get("label") in ("N", "T")]
    bits = [Bit(i, r) for i, r in enumerate(pool)]
    w, tot = natural_weights(bits)
    print(f"TMR_PAIRS pool={len(bits)} total_natural_pairs={tot}")
    for cell, _ in CELLS:
        print(f"  w[{cell:5s}] = {w[cell]/tot:.8f} ({w[cell]})")

    rows, uses = draw_pairs(bits, args.seed, prefix=args.prefix)
    p_tsv = out_dir / "phase_b_pairs.tsv"
    with p_tsv.open("w", encoding="utf-8") as f:
        f.write("\t".join(PAIR_COLS) + "\n")
        for r in rows:
            f.write("\t".join(r[c] for c in PAIR_COLS) + "\n")

    meta = {
        "seed": args.seed,
        "pool_size": len(bits),
        "total_natural_pairs": tot,
        "weights": {c: w[c] / tot for c, _ in CELLS},
        "n_pairs": len(rows),
        "by_cell": dict(Counter(r["cell"] for r in rows)),
    }
    (out_dir / "phase_b_pairs_meta.json").write_text(json.dumps(meta, indent=2) + "\n", encoding="utf-8")
    print(f"TMR_PAIRS done ok n={len(rows)} out={p_tsv}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

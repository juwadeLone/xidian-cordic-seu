#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Deterministic Phase B double-fault pair sampler for RSR-v4P v4.

Matches RSR-v4P v2 / RSR v3.2 frozen phase_b_pairs.py methodology:
  - Pool P: all Phase A shots whose label is in {N, T, A} (F and U excluded)
  - Cells (first rule matching unordered pair {x, y}):
      AA, AT, AN, TT-near (|s1 - s2| <= 2), TT-far, TN, NN
  - Exact natural-pair weights w_c over all ordered distinct-bit, distinct-frame pairs in P
  - Bit usage cap = 3 across all cells; no two bits from the same CRAM frame paired
  - Outputs: phase_b_pool.tsv, phase_b_pairs.tsv, phase_b_steps.tsv
"""
from __future__ import annotations

import argparse
import hashlib
import json
import random
import sys
from collections import Counter, defaultdict
from pathlib import Path

CAP = 3
NEAR = 2
DEFAULT_CELLS = (
    ("AA", 25),
    ("AT", 75),
    ("AN", 50),
    ("TT-near", 125),
    ("TT-far", 125),
    ("TN", 100),
    ("NN", 100),
)
SMALL = ("AA", "TT-near")
POOL_COLS = ("s_shot", "sem_n", "frame", "group", "class", "iter", "label", "s_class", "s_mask", "uses")
PAIR_COLS = (
    "run", "pair", "cell", "first_sem_n", "second_sem_n",
    "first_s_shot", "second_s_shot", "first_group", "second_group",
    "first_iter", "second_iter", "first_label", "second_label",
    "first_frame", "second_frame",
)
STEP_COLS = ("trial", "step", "from_shot", "sem_n", "iter", "class", "group", "cell", "s_label")


def sha256_file(path) -> str:
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def read_tsv(path):
    with open(path, encoding="utf-8") as f:
        hdr = f.readline().rstrip("\n").split("\t")
        return [dict(zip(hdr, ln.rstrip("\n").split("\t"))) for ln in f if ln.strip()]


def parse_quotas(spec: str):
    if not spec:
        return list(DEFAULT_CELLS)
    out = []
    for tok in spec.split(","):
        k, v = tok.split("=")
        out.append((k.strip(), int(v.strip())))
    return out


class Bit:
    __slots__ = ("i", "shot", "sem_n", "frame", "group", "bit_class", "iter", "label", "s_class", "s_mask", "keys", "tkey")

    def __init__(self, i: int, t: dict, c: dict):
        self.i = i
        self.shot = t["shot"]
        self.sem_n = t["sem_n"].upper()
        self.group = t["group"]
        self.bit_class = t.get("class", "-")
        self.iter = t["iter"]
        self.label = c["label"]
        self.s_class = c["class"]
        self.s_mask = c["mask_B"]
        self.frame = (int(self.sem_n, 16) >> 12) & 0x1FFFF
        self.keys = frozenset(int(x) for x in self.iter.split("+")) if self.iter not in ("-", "") else frozenset()
        self.tkey = (self.label, tuple(sorted(self.keys)))


def near(x: Bit, y: Bit) -> bool:
    return any(abs(a - b) <= NEAR for a in x.keys for b in y.keys)


def cell_of(x: Bit, y: Bit) -> str:
    ls = sorted((x.label, y.label))
    if ls == ["A", "A"]:
        return "AA"
    if ls == ["A", "T"]:
        return "AT"
    if ls == ["A", "N"]:
        return "AN"
    if ls == ["T", "T"]:
        return "TT-near" if near(x, y) else "TT-far"
    if ls == ["N", "T"]:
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
    for ta in sorted(n):
        for tb in sorted(n):
            k = n[ta] * n[tb] - same[(ta, tb)]
            if k:
                w[cell_of(rep[ta], rep[tb])] += k
    return w, sum(w.values())


def rng_for(seed, name: str):
    return random.Random(int(hashlib.sha256(f"{seed}:{name}".encode()).hexdigest()[:16], 16))


def load_pool(targets_path, classes_path):
    tg = read_tsv(targets_path)
    cl = {r["shot"]: r for r in read_tsv(classes_path)}
    lab = Counter()
    bits = []
    for t in tg:
        c = cl.get(t["shot"])
        if c is None:
            raise ValueError(f"shot {t['shot']} missing in classes table")
        if c["sem_n"].upper() != t["sem_n"].upper():
            raise ValueError(f"{t['shot']}: sem_n mismatch between targets and classes")
        lab[c["label"]] += 1
        if c["label"] in ("N", "T", "A"):
            bits.append(Bit(len(bits), t, c))
    return bits, lab, len(tg)


def draw(bits, cells, seed, cap=CAP):
    uses, chosen, pairs, report = Counter(), set(), [], []
    by = {l: [b for b in bits if b.label == l] for l in "NTA"}
    src = {"AT": ("A", "T"), "AN": ("A", "N"), "TT-far": ("T", "T"), "TN": ("T", "N"), "NN": ("N", "N")}
    for cell, want in cells:
        rng = rng_for(seed, cell)
        got = []
        if cell in SMALL:
            g = by["A"] if cell == "AA" else by["T"]
            cand = sorted(
                (x.i, y.i) for x in g for y in g
                if x.i < y.i and x.frame != y.frame and cell_of(x, y) == cell
            )
            rng.shuffle(cand)
            blocked = 0
            for i, j in cand:
                if len(got) == want:
                    break
                if uses[i] >= cap or uses[j] >= cap:
                    blocked += 1
                    continue
                got.append((i, j))
                uses[i] += 1
                uses[j] += 1
            short = "" if len(got) == want else f"  SHORT {want - len(got)}"
            report.append(f"  {cell:<7s} want {want:3d} got {len(got):3d}  admissible={len(cand)} cap_blocked={blocked}{short}")
        else:
            sa, sb = by[src[cell][0]], by[src[cell][1]]
            tries, limit = 0, 2000000
            while len(got) < want and tries < limit:
                tries += 1
                if not sa or not sb:
                    break
                x, y = rng.choice(sa), rng.choice(sb)
                if x.i == y.i or x.frame == y.frame:
                    continue
                key = (min(x.i, y.i), max(x.i, y.i))
                if key in chosen or cell_of(x, y) != cell or uses[x.i] >= cap or uses[y.i] >= cap:
                    continue
                got.append(key)
                chosen.add(key)
                uses[x.i] += 1
                uses[y.i] += 1
            short = "" if len(got) == want else f"  SHORT {want - len(got)}"
            report.append(f"  {cell:<7s} want {want:3d} got {len(got):3d}  rejection draws={tries}{short}")
        for i, j in got:
            chosen.add((i, j))
            first, second = (i, j) if rng.random() < 0.5 else (j, i)
            pairs.append((cell, first, second))
    order = list(range(len(pairs)))
    rng_for(seed, "order").shuffle(order)
    return [pairs[k] for k in order], uses, report


def write_tsv(path: Path, cols, rows):
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write("\t".join(cols) + "\n")
        for r in rows:
            f.write("\t".join(str(r[c]) for c in cols) + "\n")


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--targets", required=True)
    ap.add_argument("--classes", required=True)
    ap.add_argument("--out-dir", required=True)
    ap.add_argument("--seed", default="rsr_v4p_v4_phase_b_v1")
    ap.add_argument("--quotas", default="")
    ap.add_argument("--cap", type=int, default=CAP)
    a = ap.parse_args(argv)

    cells = parse_quotas(a.quotas)
    out = Path(a.out_dir)
    out.mkdir(parents=True, exist_ok=True)

    bits, lab, n_all = load_pool(a.targets, a.classes)
    nF = lab["F_alarm"] + lab["F_silent"]
    den = lab["N"] + lab["T"] + lab["A"] + nF
    q = nF / den if den else 0.0
    print(f"V4P4B_PAIRS targets={n_all} labels={dict(sorted(lab.items()))} q={q:.6f} pool_P={len(bits)}")
    w, total = natural_weights(bits)
    for c, _want in cells:
        print(f"  natural {c:<7s}: {w[c]:12d}  w={w[c]/total:.8f}")

    pairs, uses, rep = draw(bits, cells, a.seed, cap=a.cap)
    for ln in rep:
        print(ln)

    pool_rows = [
        {
            "s_shot": b.shot, "sem_n": b.sem_n, "frame": f"{b.frame:05x}",
            "group": b.group, "class": b.bit_class, "iter": b.iter,
            "label": b.label, "s_class": b.s_class, "s_mask": b.s_mask, "uses": uses[b.i],
        }
        for b in bits
    ]
    pair_rows, step_rows = [], []
    for run, (cell, fi, si) in enumerate(pairs, 1):
        pid = f"v4p4b_{run:04d}"
        x, y = bits[fi], bits[si]
        assert x.sem_n != y.sem_n and x.frame != y.frame
        pair_rows.append({
            "run": run, "pair": pid, "cell": cell,
            "first_sem_n": x.sem_n, "second_sem_n": y.sem_n,
            "first_s_shot": x.shot, "second_s_shot": y.shot,
            "first_group": x.group, "second_group": y.group,
            "first_iter": x.iter, "second_iter": y.iter,
            "first_label": x.label, "second_label": y.label,
            "first_frame": f"{x.frame:05x}", "second_frame": f"{y.frame:05x}",
        })
        for step, b in ((1, x), (2, y)):
            step_rows.append({
                "trial": pid, "step": step, "from_shot": b.shot, "sem_n": b.sem_n,
                "iter": b.iter, "class": b.bit_class, "group": b.group, "cell": cell, "s_label": b.label,
            })

    write_tsv(out / "phase_b_pool.tsv", POOL_COLS, pool_rows)
    write_tsv(out / "phase_b_pairs.tsv", PAIR_COLS, pair_rows)
    write_tsv(out / "phase_b_steps.tsv", STEP_COLS, step_rows)
    meta = {
        "targets": str(a.targets), "targets_sha256": sha256_file(a.targets),
        "classes": str(a.classes), "classes_sha256": sha256_file(a.classes),
        "seed": a.seed, "cap": a.cap, "quotas": dict(cells),
        "pool_P": len(bits), "single_labels": dict(sorted(lab.items())), "q": q,
        "natural_weights": {c: w[c] / total for c, _ in cells},
        "n_pairs": len(pair_rows), "distinct_bits_used": sum(1 for v in uses.values() if v > 0),
        "pairs_sha256": sha256_file(out / "phase_b_pairs.tsv"),
        "steps_sha256": sha256_file(out / "phase_b_steps.tsv"),
    }
    (out / "phase_b_meta.json").write_text(json.dumps(meta, indent=2), encoding="utf-8")
    print(f"V4P4B_PAIRS ok pairs={len(pair_rows)} distinct_bits={meta['distinct_bits_used']} sha256={meta['pairs_sha256'][:16]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

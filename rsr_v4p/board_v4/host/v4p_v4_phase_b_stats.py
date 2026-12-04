#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Frozen Phase B double-fault statistics for RSR-v4P v4 (apples-to-apples with RSR-v4P v2 / RSR v3.2)."""
from __future__ import annotations

import argparse
import math
import sys
from collections import Counter
from pathlib import Path

HOST_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(HOST_DIR))
import v4p_v4_phase_b_pairs as G  # noqa: E402

CELLS = [c for c, _ in G.DEFAULT_CELLS]
LABELS = ("N", "T", "A", "F_alarm", "F_silent", "U")


def wilson(k: int, n: int, z: float = 1.959964):
    if not n:
        return float("nan"), float("nan")
    p = k / n
    d = 1 + z * z / n
    c = (p + z * z / (2 * n)) / d
    h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / d
    return max(0.0, c - h), min(1.0, c + h)


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--targets", required=True)
    ap.add_argument("--classes", required=True)
    ap.add_argument("--pairs", required=True)
    ap.add_argument("--trials", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--boot", type=int, default=10000)
    ap.add_argument("--seed", type=int, default=20261130)
    a = ap.parse_args(argv)

    import numpy as np
    bits, lab, n_all = G.load_pool(a.targets, a.classes)
    nF = lab["F_alarm"] + lab["F_silent"]
    den = lab["N"] + lab["T"] + lab["A"] + nF
    q = nF / den
    cl = G.read_tsv(a.classes)
    nF32 = sum(1 for r in cl if r["label"].startswith("F") and int(r["maxerr"]) > 32)
    q32 = nF32 / den
    by_sem = {b.sem_n: b for b in bits}
    pairs = G.read_tsv(a.pairs)
    got = {r["trial"]: r for r in G.read_tsv(a.trials)}
    w, total = G.natural_weights(bits)
    wt = {c: w[c] / total for c in CELLS}

    res = {c: Counter() for c in CELLS}
    missing, flines = [], []
    first_xtab = Counter()

    for p in pairs:
        r = got.get(p["pair"])
        if r is None:
            missing.append(p["pair"])
            continue
        c = res[p["cell"]]
        lb = r["label"] if r["label"] in LABELS else "U"
        c[lb] += 1
        c["hang"] += int(r["class"] == "HANG")
        if lb == "T" and int(r.get("n_removed") or 0) >= 2:
            c["dual_T"] += 1
        if lb.startswith("F"):
            c["F"] += 1
            c["F32"] += int(r["bad32"] not in ("-", "0"))
            flines.append("\t".join((
                p["pair"], p["cell"], lb, p["first_s_shot"], p["first_label"], p["first_group"], p["first_iter"],
                p["second_s_shot"], p["second_label"], p["second_group"], p["second_iter"],
                f"s1={r['first_label']}", f"mask={r['mask_B']}", f"bad={r['bad']}", f"bad32={r['bad32']}", f"max={r['maxerr']}",
            )))
        if r["first_label"] != "-":
            first_xtab[(p["first_label"], r["first_label"])] += 1

    txt = []
    say = txt.append
    say(f"pairs sha256 {G.sha256_file(a.pairs)}")
    say(f"single shots {n_all} classified {den}: N {lab['N']} T {lab['T']} A {lab['A']} F {nF}; q>0 {q:.6f} q>32 {q32:.6f}; pool P {len(bits)}")
    say(f"pairs in table {len(pairs)}, judged/present {len(pairs) - len(missing)}, missing {len(missing)}")
    say("")
    say("cell      w_c         pairs  N    T(2st) A    F_al F_si U(h) judged fail  rate%   Wilson95%        F>32  rate%")
    ph = ph32 = cover = 0.0
    for c in CELLS:
        r = res[c]
        judged = r["N"] + r["T"] + r["A"] + r["F"]
        lo, hi = wilson(r["F"], judged)
        rate = r["F"] / judged if judged else float("nan")
        rate32 = r["F32"] / judged if judged else float("nan")
        say(f"{c:<8s}  {wt[c]:.6f}  {sum(r[k] for k in LABELS):5d}  {r['N']:<4d} {r['T']:<3d}({r['dual_T']:<2d}) {r['A']:<4d} "
            f"{r['F_alarm']:<4d} {r['F_silent']:<4d} {r['U']}({r['hang']})  {judged:5d} {r['F']:4d}  {100*rate:6.2f}  "
            f"{100*lo:5.2f} - {100*hi:5.2f}   {r['F32']:4d}  {100*rate32:6.2f}")
        if judged:
            ph += wt[c] * rate
            ph32 += wt[c] * rate32
            cover += wt[c]

    u = lambda p: 1 - (1 - q) ** 2 + (1 - q) ** 2 * p  # noqa: E731
    u32 = lambda p: 1 - (1 - q32) ** 2 + (1 - q32) ** 2 * p  # noqa: E731
    types = sorted({b.tkey for b in bits})
    tix = {t: i for i, t in enumerate(types)}
    rep = {}
    for b in bits:
        rep.setdefault(b.tkey, b)
    M = {c: np.zeros((len(types), len(types))) for c in CELLS}
    for ta in types:
        for tb in types:
            M[G.cell_of(rep[ta], rep[tb])][tix[ta], tix[tb]] = 1.0
    tg = {t["shot"]: t for t in G.read_tsv(a.targets)}
    kind, failed32 = [], []
    for r in cl:
        if r["label"] in ("N", "T", "A"):
            kind.append(tix[by_sem[tg[r["shot"]]["sem_n"].upper()].tkey])
            failed32.append(False)
        elif r["label"].startswith("F"):
            kind.append(-1)
            failed32.append(int(r["maxerr"]) > 32)
    kind = np.array(kind)
    failed32 = np.array(failed32, dtype=bool)
    rng = np.random.default_rng(a.seed)
    rates = {c: (res[c]["F"], res[c]["F32"], res[c]["N"] + res[c]["T"] + res[c]["A"] + res[c]["F"]) for c in CELLS}
    bp, bu, bp32, bu32 = [], [], [], []
    for _ in range(a.boot):
        sample_idx = rng.integers(0, len(kind), len(kind))
        s = kind[sample_idx]
        qb = float((s == -1).mean())
        qb32 = float(failed32[sample_idx].mean())
        n = np.bincount(s[s >= 0], minlength=len(types)).astype(float)
        tot = n.sum() ** 2 - (n ** 2).sum()
        p1 = p2 = 0.0
        for c in CELLS:
            k, k32, m = rates[c]
            if not m:
                continue
            wc = (n @ M[c] @ n - (np.diag(M[c]) * n ** 2).sum()) / tot
            p1 += wc * rng.binomial(m, k / m) / m
            p2 += wc * rng.binomial(m, k32 / m) / m
        bp.append(p1); bp32.append(p2)
        bu.append(1 - (1 - qb) ** 2 + (1 - qb) ** 2 * p1)
        bu32.append(1 - (1 - qb32) ** 2 + (1 - qb32) ** 2 * p2)
    pc = lambda v: (100 * float(np.percentile(v, 2.5)), 100 * float(np.percentile(v, 97.5)))  # noqa: E731
    say("")
    say(f"weight covered {cover:.6f}")
    lo1, hi1 = pc(bp); lo2, hi2 = pc(bp32)
    ulo1, uhi1 = pc(bu); ulo2, uhi2 = pc(bu32)
    say(f"natural pair of P, criterion 1 (>0 LSB):  p-hat = {100*ph:.3f}%  (95% boot: {lo1:.3f} - {hi1:.3f}%)")
    say(f"natural pair of P, criterion 2 (>32 LSB): p-hat = {100*ph32:.3f}%  (95% boot: {lo2:.3f} - {hi2:.3f}%)")
    say(f"any two shots,     criterion 1 (>0 LSB):  u     = {100*u(ph):.3f}%  (95% boot: {ulo1:.3f} - {uhi1:.3f}%); single-shot term 1-(1-q)^2 = {100*(1-(1-q)**2):.3f}%")
    say(f"any two shots,     criterion 2 (>32 LSB):  u     = {100*u32(ph32):.3f}%  (95% boot: {ulo2:.3f} - {uhi2:.3f}%); single-shot term 1-(1-q32)^2 = {100*(1-(1-q32)**2):.3f}%")
    say("")
    say("step-1 reproduction (Phase A -> Phase B step 1): " + "; ".join(f"{k[0]}->{k[1]}:{v}" for k, v in sorted(first_xtab.items())))

    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    (out / "summary.txt").write_text("\n".join(txt) + "\n", encoding="utf-8")
    (out / "failures.tsv").write_text("\n".join(flines) + ("\n" if flines else ""), encoding="utf-8")
    print("\n".join(txt))
    return 0


if __name__ == "__main__":
    sys.exit(main())

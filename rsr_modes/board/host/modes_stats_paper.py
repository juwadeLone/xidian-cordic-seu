#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""CR-aligned statistical analyzer for multi-mode CORDIC SEU campaigns (Table II-V, Fig. 10-12).

Matches manuscript.pdf / analysis/paper/make_numbers_v4.py / analysis/paper/tolerance_v4.py verbatim:
  1. RSR single-upset rules:
     - HANG (A.n_out < A.n_expected or B.n_out < B.n_expected or hang=True) -> U (with separate
       sensitivity metric q_with_hang = (F + n_hang) / (valid + n_hang)).
     - Clause (i): uses `wrong_legal` (outputs matching NONE of REF[10..13]) and `last_wrong`
       with mode-verified (LAT, PAUSE, EVP, WIN).
     - Clause (ii): final 8,192 outputs of Run B match REF[n_act] bit-for-bit.
  2. Tolerance curve (`tolerance_v4.py`):
     - m >= E for E in (1, 2, 3, 4, 8, 16, 32, 64, 128, 256, 512, 1024).
     - Unp: m = max_abs_lsb (INF if F with count/stamp/proto error or max_abs_lsb==0).
     - TMR-D: m = max_abs_lsb if F (INF if count/stamp/proto error), else 0.
     - RSR: Clause-(ii) F -> tail_maxerr + D_tail[n_act]; Clause-(i)-only F -> INF;
            N / T / A -> D_tail[n_act] (NOTE: A shots are scored by D_tail[n_act], NOT INF!).
  3. Fig. 11 recovery transient & throughput (`make_numbers_v4.py`):
     - Recovery latency = est_clk(last_wrong_legal, events) for evicted T shots with wrong_legal > 0.
     - Throughput = n_valid / (n_valid + mode(notready on N shots)).
  4. RSR Phase B two-eviction recovery count:
     - Counts ONLY pairs whose final outcome is `T` with popcount(mask_B) >= 2 (NOT `A` pairs).
  5. Table V stratified two-upset estimates p_hat and u with 10,000-rep bootstrap 95% CI.
"""
from __future__ import annotations

import csv
import gzip
import json
import math
import sys
from collections import Counter, defaultdict
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import numpy as np

ACT_TYPES = {1, 4, 5, 6}
# Default CR/modes RSR timing constants: LAT_EST, PAUSE_EST, EVP_EST, WIN.
# Clause-(i) constant verification record (FIX_review.md section 4.5, TASK_fix2 item 5):
#   - F1 xsim measurement of all 5 modes (TIMING_CHECK) gave LAT=14, PAUSE=17, EVP=18, WIN=17
#     identical for HV/CV/LR/LV/HR (the +1/-1 deltas vs the constants below are the stamp
#     indexing convention; the constants below are the CR v4p values kept for consistency).
#   - Ledger verification: >99% of pre-action wrong words satisfy stamp = est_clk + 2;
#     pause 17 matches notready counts (e.g. 1,921 = 113 x 17);
#     minimum passing margin 22 cycles, all failing margins <= -12,274 -> no verdict is
#     affected by the constants' exact values, so the CR values are retained unchanged.
DEFAULT_TIMING = (13, 17, 19, 17)  # LAT_EST, PAUSE_EST, EVP_EST, WIN (CR v4p values)
RSR_CELLS = ("AA", "AT", "AN", "TT-near", "TT-far", "TN", "NN")
TMR_CELLS = ("X-TT", "X-TN", "C-TT", "V", "D-TT", "D-TN", "NN")
TOL_E = (1, 2, 3, 4, 8, 16, 32, 64, 128, 256, 512, 1024)
INF_ERR = 1 << 20


def wilson(k: int, n: int, z: float = 1.959964) -> Tuple[float, float]:
    if n <= 0:
        return float("nan"), float("nan")
    p = k / n
    d = 1.0 + z * z / n
    c = (p + z * z / (2.0 * n)) / d
    h = z * math.sqrt(p * (1.0 - p) / n + z * z / (4.0 * n * n)) / d
    return max(0.0, c - h), min(1.0, c + h)


def load_jsonl(path: Path) -> List[dict]:
    if path.suffix == ".gz":
        lines = gzip.decompress(path.read_bytes()).decode("utf-8").splitlines()
    else:
        lines = path.read_text(encoding="utf-8").splitlines()
    return [json.loads(ln) for ln in lines if ln.strip()]


def load_tsv(path: Path) -> List[dict]:
    with open(path, encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f, delimiter="\t"))


def est_clk(i: int, events: list, timing: Tuple[int, int, int, int] = DEFAULT_TIMING) -> int:
    lat, pause, evp, _win = timing
    t = i + lat + pause * (i // 256)
    for _ in range(3):
        k = sum(1 for e in events if e[1] in ACT_TYPES and e[0] < t)
        t = i + lat + pause * (i // 256) + evp * k
    return t


def is_rsr_hang(rec: dict) -> bool:
    """CR hang rule (v4p_v4_scout.py:286): ANY run with n_out < n_expected is HANG -> U."""
    if rec.get("hang"):
        return True
    for k in ("A", "B"):
        rk = rec.get(k)
        if isinstance(rk, dict):
            if rk.get("hang"):
                return True
            no = rk.get("n_out")
            ne = rk.get("n_expected")
            if no is not None and ne is not None and int(no) < int(ne):
                return True
    return False


def rsr_clause_i(A: dict, B: dict, timing: Tuple[int, int, int, int] = DEFAULT_TIMING) -> Tuple[str, Optional[int]]:
    """CR Clause (i) on Runs A & B using `wrong_legal` (falls back to `wrong` for legacy records)."""
    _lat, _pause, _evp, win = timing
    wA = int(A.get("wrong_legal", A.get("wrong", 0)))
    wB = int(B.get("wrong_legal", B.get("wrong", 0)))
    acts = [("A", e) for e in A.get("events", []) if e[1] in ACT_TYPES] + \
           [("B", e) for e in B.get("events", []) if e[1] in ACT_TYPES]
    if not acts:
        return ("noaction" if (wA or wB) else "pass"), None
    run, ev = acts[-1]
    X = A if run == "A" else B
    wX = wA if run == "A" else wB
    if run == "A" and wB:
        return "wrongB", None
    if not wX:
        return "pass", None
    lw = int(X.get("last_wrong", -1))
    lw_clk = est_clk(lw, X.get("events", []), timing=timing)
    margin = int(ev[0]) + win - lw_clk
    return ("pass" if margin >= 0 else "late"), margin


def rsr_rule_x_runs(rec: dict) -> List[str]:
    """Rule X (author decision 2026-12-08, FIX_review.md section 3.1): ANY run whose output
    word count exceeds the valid-sample count (n_out > n_expected, i.e. underflow > 0 in the
    absence of fifo_ovf) is a failure.  Output count BELOW valid samples stays HANG -> U.
    Returns the list of violating runs ("A"/"B"); empty list = no violation.
    Applies to Phase A and Phase B; bits judged F by rule X do not enter the pair pool."""
    bad = []
    for k in ("A", "B"):
        rk = rec.get(k)
        if not isinstance(rk, dict):
            continue
        no, ne = rk.get("n_out"), rk.get("n_expected")
        if no is not None and ne is not None and int(no) > int(ne):
            bad.append(k)
    return bad


def rsr_final_label_no_rulex(rec: dict, timing: Tuple[int, int, int, int] = DEFAULT_TIMING) -> Tuple[str, str, Optional[int]]:
    """Pre-rule-X CR final label (the baseline already used in the delivered statistics):
    HANG -> U; otherwise Clause (i) + Clause (ii), with no n_out > n_expected rule."""
    raw_lbl = rec.get("label", "U")
    if raw_lbl == "U" or is_rsr_hang(rec) or rec.get("class") in ("HANG", "REPAIR_UNCONFIRMED"):
        return "U", "U", None
    ci, margin = rsr_clause_i(rec["A"], rec["B"], timing=timing)
    if raw_lbl in ("F_alarm", "F_silent"):
        return raw_lbl, ci, margin
    if ci != "pass":
        alarm_b = bool(rec["B"]["stat"].get("alarm"))
        return ("F_alarm" if alarm_b else "F_silent"), ci, margin
    return raw_lbl, ci, margin


def rsr_final_label(rec: dict, timing: Tuple[int, int, int, int] = DEFAULT_TIMING) -> Tuple[str, str, Optional[int]]:
    """CR-aligned final label: HANG -> U; rule X (n_out > n_expected in any run) -> F;
    else Clause (i) + Clause (ii).  Original ledger labels are never modified; the rule-X
    label is computed offline and stored alongside (FIX_review.md section 3.1)."""
    raw_lbl = rec.get("label", "U")
    if raw_lbl == "U" or is_rsr_hang(rec) or rec.get("class") in ("HANG", "REPAIR_UNCONFIRMED"):
        return "U", "U", None
    ci, margin = rsr_clause_i(rec["A"], rec["B"], timing=timing)
    if raw_lbl in ("F_alarm", "F_silent"):
        return raw_lbl, ci, margin
    if rsr_rule_x_runs(rec):
        alarm_b = bool(rec["B"]["stat"].get("alarm"))
        return ("F_alarm" if alarm_b else "F_silent"), "ruleX:" + "+".join(rsr_rule_x_runs(rec)), margin
    if ci != "pass":
        alarm_b = bool(rec["B"]["stat"].get("alarm"))
        return ("F_alarm" if alarm_b else "F_silent"), ci, margin
    return raw_lbl, ci, margin


def analyze_unp(shots_path: Path, n_pop: int) -> dict:
    recs = load_jsonl(shots_path)
    c = Counter(r["label"] for r in recs)
    u_cnt = c["U"]
    valid = len(recs) - u_cnt
    f_cnt = c["F"]
    q = f_cnt / valid if valid else float("nan")
    lo, hi = wilson(f_cnt, valid)
    u_pair = 1.0 - (1.0 - q) ** 2 if valid else float("nan")
    u_lo = 1.0 - (1.0 - lo) ** 2 if valid else float("nan")
    u_hi = 1.0 - (1.0 - hi) ** 2 if valid else float("nan")

    # CR tolerance_v4.py: m >= E; F with count/stamp/proto or m==0 -> INF_ERR
    errs = []
    for r in recs:
        if r["label"] == "U":
            continue
        if r["label"] != "F":
            errs.append(0)
        else:
            m = int(r.get("max_abs_lsb", 0))
            if r.get("err_count") or r.get("err_stamp") or r.get("err_proto") or m == 0:
                errs.append(INF_ERR)
            else:
                errs.append(m)
    tol = {str(E): {"count": sum(1 for m in errs if m >= E),
                    "rate": sum(1 for m in errs if m >= E) / valid if valid else float("nan")}
           for E in TOL_E}

    by_grp = Counter(r.get("group", r.get("subclass", "-")) for r in recs if r["label"] == "F")
    return {
        "arch": "Unp", "n_pop": n_pop, "attempted": len(recs),
        "valid": valid, "U": u_cnt, "N": c["N"], "F": f_cnt,
        "q": q, "q_ci95": [lo, hi], "sigma": q * n_pop if valid else float("nan"),
        "u_analytic": u_pair, "u_analytic_ci95": [u_lo, u_hi],
        "tolerance_curve": tol, "fail_by_group": dict(by_grp.most_common()),
    }


def analyze_tmr(shots_a_path: Path, n_pop: int, pairs_tsv: Optional[Path] = None,
                shots_b_path: Optional[Path] = None, boot: int = 10000, seed: int = 20261207) -> dict:
    recs_a = load_jsonl(shots_a_path)
    c = Counter(r["label"] for r in recs_a)
    u_cnt = c["U"]
    valid = len(recs_a) - u_cnt
    f_cnt = c["F"]
    q = f_cnt / valid if valid else float("nan")
    lo, hi = wilson(f_cnt, valid)

    errs = []
    for r in recs_a:
        if r["label"] == "U":
            continue
        if r["label"] != "F":
            errs.append(0)
        else:
            # CR tolerance_v4.py: F scored by max_abs_lsb.  Observer/proto (CRC) flags do NOT
            # force INF (FIX_review.md section 4.3); only count/stamp stream corruption or a
            # zero measured error (incomparable output) does.
            m = int(r.get("max_abs_lsb", 0))
            if r.get("err_count") or r.get("err_stamp") or m == 0:
                errs.append(INF_ERR)
            else:
                errs.append(m)
    tol = {str(E): {"count": sum(1 for m in errs if m >= E),
                    "rate": sum(1 for m in errs if m >= E) / valid if valid else float("nan")}
           for E in TOL_E}

    by_grp = Counter(r.get("subclass", r.get("plane", "-")) for r in recs_a if r["label"] == "F")
    out = {
        "arch": "TMR-D", "n_pop": n_pop, "attempted": len(recs_a),
        "valid": valid, "U": u_cnt, "N": c["N"], "T": c["T"], "F": f_cnt,
        "q": q, "q_ci95": [lo, hi], "sigma": q * n_pop if valid else float("nan"),
        "tolerance_curve": tol, "fail_by_group": dict(by_grp.most_common()),
    }

    if pairs_tsv and shots_b_path and pairs_tsv.exists() and shots_b_path.exists():
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        import modes_tmrd_pairs as TP
        pairs = load_tsv(pairs_tsv)
        recs_b = {r["pair"]: r for r in load_jsonl(shots_b_path)}
        cls_a = [r for r in recs_a if r["label"] in ("N", "T", "F")]
        pool_a = [r for r in recs_a if r["label"] in ("N", "T")]
        bits = [TP.Bit(i, r) for i, r in enumerate(pool_a)]
        w_exact, total = TP.natural_weights(bits)

        k1, k32, n_j, u_b = Counter(), Counter(), Counter(), Counter()
        for p in pairs:
            r = recs_b.get(p["pair"])
            cell = p["cell"]
            if not r or r["outcome"] not in ("OK", "FAIL"):
                u_b[cell] += 1
                continue
            n_j[cell] += 1
            if r["outcome"] == "FAIL":
                k1[cell] += 1
                if r.get("r2_gt32"):
                    k32[cell] += 1

        cells = list(TMR_CELLS)
        types = sorted({b.tkey for b in bits})
        tix = {t: i for i, t in enumerate(types)}
        rep = {}
        for b in bits:
            rep.setdefault(b.tkey, b)
        K = np.array([[cells.index(TP.cell_of(rep[ta], rep[tb])) for tb in types] for ta in types])
        nt = len(types)
        bit_t = np.array([tix[b.tkey] for b in bits])
        in_frame = defaultdict(list)
        for b in bits:
            in_frame[b.frame].append(b.i)
        sx = np.array([x for v in in_frame.values() for x in v for _y in v], dtype=np.int64)
        sy = np.array([y for v in in_frame.values() for _x in v for y in v], dtype=np.int64)
        s_flat = bit_t[sx] * nt + bit_t[sy]
        pos_in_cls = {r["sem_n"].upper(): i for i, r in enumerate(cls_a)}
        bit_c = np.array([pos_in_cls[b.sem_n] for b in bits], dtype=np.int64)
        is_F = np.array([r["label"] == "F" for r in cls_a], dtype=np.float64)
        K_flat = K.ravel()

        def weights(m_bits):
            n_t = np.bincount(bit_t, weights=m_bits, minlength=nt)
            same = np.bincount(s_flat, weights=m_bits[sx] * m_bits[sy], minlength=nt * nt)
            C = np.outer(n_t, n_t).ravel() - same
            return np.bincount(K_flat, weights=C, minlength=len(cells))

        p_cell = np.array([k1[c] / n_j[c] if n_j[c] else 0.0 for c in cells])
        w_vec = np.array([w_exact[c] / total for c in cells])
        p_hat = float(np.dot(w_vec, p_cell))
        u_est = 1.0 - (1.0 - q) ** 2 + ((1.0 - q) ** 2) * p_hat

        rng = np.random.default_rng(seed)
        p_boot = np.empty(boot, dtype=np.float64)
        u_boot = np.empty(boot, dtype=np.float64)
        n_cls = len(cls_a)
        n_cell_arr = np.array([n_j[c] for c in cells], dtype=np.int64)
        for b_i in range(boot):
            cnt_c = rng.multinomial(n_cls, np.full(n_cls, 1.0 / n_cls))
            q_b = float(np.dot(cnt_c, is_F)) / n_cls
            w_b = weights(cnt_c[bit_c].astype(np.float64))
            tot_b = w_b.sum()
            w_b = w_b / tot_b if tot_b > 0 else w_vec
            r_b = np.array([rng.binomial(n_cell_arr[j], p_cell[j]) / n_cell_arr[j] if n_cell_arr[j] else 0.0
                            for j in range(len(cells))])
            pb = float(np.dot(w_b, r_b))
            p_boot[b_i] = pb
            u_boot[b_i] = 1.0 - (1.0 - q_b) ** 2 + ((1.0 - q_b) ** 2) * pb

        cell_rows = {}
        for c_name in cells:
            clo, chi = wilson(k1[c_name], n_j[c_name])
            cell_rows[c_name] = {
                "weight": w_exact[c_name] / total,
                "judged": n_j[c_name], "fail": k1[c_name], "fail_gt32": k32[c_name], "U": u_b[c_name],
                "rate": k1[c_name] / n_j[c_name] if n_j[c_name] else float("nan"), "ci95": [clo, chi],
            }
        out["phase_b"] = {
            "attempted": len(pairs), "judged": sum(n_j.values()), "U": sum(u_b.values()),
            "p_hat": p_hat, "p_hat_ci95": [float(np.percentile(p_boot, 2.5)), float(np.percentile(p_boot, 97.5))],
            "u": u_est, "u_ci95": [float(np.percentile(u_boot, 2.5)), float(np.percentile(u_boot, 97.5))],
            "cells": cell_rows,
        }
    return out


def analyze_rsr(shots_a_path: Path, n_pop: int, d_tail: Dict[int, int],
                pairs_tsv: Optional[Path] = None, shots_b_path: Optional[Path] = None,
                timing: Tuple[int, int, int, int] = DEFAULT_TIMING,
                boot: int = 10000, seed: int = 20261207) -> dict:
    recs_a = load_jsonl(shots_a_path)
    raw_c, fin_c, by_grp = Counter(), Counter(), Counter()
    reclass = []
    clause_i_dropped_sems = set()
    n_hang = 0

    # Fig 11: recovery transient (est_clk of last_wrong_legal) & throughput (mode of N notready)
    rec_last_wrong_clks = []
    rec_ev_lat_clks = []
    rec_wrong_words = []
    rec_legacy_skipped = 0
    n_notready = []
    n_valid_stream = 29016

    e_tol = []
    for r in recs_a:
        raw_lbl = r.get("label", "U")
        raw_c[raw_lbl] += 1
        fl, ci, margin = rsr_final_label(r, timing=timing)
        fl_pre, _ci_pre, _m_pre = rsr_final_label_no_rulex(r, timing=timing)
        fin_c[fl] += 1

        if fl == "U":
            if is_rsr_hang(r):
                n_hang += 1
            continue

        n_valid_stream = int(r["B"].get("n_expected", n_valid_stream))
        # "Reclassified" means the pre-rule-X CR final label changes when rule X is
        # applied.  In particular a raw-T shot already judged F by ordinary Clause (i)
        # (e.g. CV rsrcva_00102) is not a rule-X reclassification merely because it also
        # emitted extra words.
        if fl != fl_pre and fl_pre in ("N", "T", "A"):
            xruns = rsr_rule_x_runs(r)
            reclass.append({
                "shot": r["shot"], "sem_n": r["sem_n"], "group": r.get("group", "-"),
                "raw_label": raw_lbl, "pre_rulex_final_label": fl_pre,
                "final_label": fl, "clause_i": ci, "margin": margin,
                "runs_violated": xruns,
                "n_out_A": r.get("A", {}).get("n_out"), "n_expected_A": r.get("A", {}).get("n_expected"),
                "n_out_B": r.get("B", {}).get("n_out"), "n_expected_B": r.get("B", {}).get("n_expected"),
            })
            clause_i_dropped_sems.add(r["sem_n"].upper())

        # CR tolerance_v4.py error assignment
        n_act_b = int(r["B"].get("n_act", 12))
        dn = int(d_tail.get(n_act_b, 0))
        if raw_lbl in ("F_alarm", "F_silent"):
            e_tol.append(int(r["B"].get("tail_maxerr", 0)) + dn)
        elif fl in ("F_alarm", "F_silent"):
            # Clause-(i)-only failure counts at every E
            e_tol.append(INF_ERR)
        else:
            # N, T, AND A shots are scored by D[n_act] (tolerance_v4.py:124-125!)
            e_tol.append(dn)

        if fl in ("F_alarm", "F_silent"):
            by_grp[r.get("group", "-")] += 1
        if fl == "N":
            n_notready.append(int(r["A"]["stat"].get("notready", 0)))
        if fl in ("T", "A"):
            # CR recovery-transient sampling (make_numbers_v4.py:226-239), FIX2_review.md
            # section 2: shots whose FINAL label (after Clause (i) and rule X) is T or A,
            # with run-A wrong words > 0 and run-B zero wrong words.  As in CR, a shot judged
            # F (by Clause (i) or by rule X, e.g. CV rsrcva_00557) is not a recovered shot,
            # and no action in run A is required (e.g. LV rsrlva_04617, whose only action is
            # in run B); the action-latency sample needs an action in run A.
            rA, rB = r["A"], r["B"]
            if "wrong_legal" not in rA or "wrong_legal" not in rB:
                # e358b9f7d (HV) ledgers count wrong words against REF[n_act] from word 0,
                # not against the legal tables; that count is not the CR quantity.
                rec_legacy_skipped += 1
            else:
                wlA, wlB = int(rA["wrong_legal"]), int(rB["wrong_legal"])
                if wlA > 0 and wlB == 0:
                    rec_wrong_words.append(wlA)
                    lw = int(rA.get("last_wrong", -1))
                    if lw >= 0:
                        rec_last_wrong_clks.append(est_clk(lw, rA.get("events", []), timing=timing))
                    ev_acts = [e for e in rA.get("events", []) if e[1] in ACT_TYPES]
                    if ev_acts:
                        rec_ev_lat_clks.append(int(ev_acts[-1][0]))

    u_cnt = fin_c["U"]
    valid = len(recs_a) - u_cnt
    f_al, f_si = fin_c["F_alarm"], fin_c["F_silent"]
    f_tot = f_al + f_si
    q = f_tot / valid if valid else float("nan")
    lo, hi = wilson(f_tot, valid)
    q_with_hang = (f_tot + n_hang) / (valid + n_hang) if (valid + n_hang) else float("nan")

    tol = {str(E): {"count": sum(1 for m in e_tol if m >= E),
                    "rate": sum(1 for m in e_tol if m >= E) / valid if valid else float("nan")}
           for E in TOL_E}

    mode_nr = Counter(n_notready).most_common(1)[0][0] if n_notready else 0
    throughput = n_valid_stream / (n_valid_stream + mode_nr) if (n_valid_stream + mode_nr) else float("nan")

    def pcts(arr):
        if not arr:
            return {}
        a = np.array(arr, dtype=np.float64)
        return {
            "n": len(arr),
            "p50": float(np.percentile(a, 50)),
            "p90": float(np.percentile(a, 90)),
            "p95": float(np.percentile(a, 95)),
            "p99": float(np.percentile(a, 99)),
            "max": float(np.max(a)),
        }

    out = {
        "arch": "RSR", "n_pop": n_pop, "attempted": len(recs_a),
        "valid": valid, "U": u_cnt, "n_hang": n_hang,
        "N": fin_c["N"], "T": fin_c["T"], "A": fin_c["A"],
        "F_alarm": f_al, "F_silent": f_si, "F": f_tot,
        "raw_counts": dict(raw_c),
        "clause_i_reclassified": reclass,
        "q": q, "q_ci95": [lo, hi], "q_with_hang": q_with_hang,
        "sigma": q * n_pop if valid else float("nan"),
        "D_tail": {str(k): v for k, v in d_tail.items()},
        "tolerance_curve": tol,
        "fail_by_group": dict(by_grp.most_common()),
        "throughput": {"mode_notready_N": mode_nr, "n_valid": n_valid_stream, "effective_throughput": throughput},
        "recovery_transient": {
            "last_wrong_clks": pcts(rec_last_wrong_clks),
            "ev_lat_clks": pcts(rec_ev_lat_clks),
            "wrong_words_legal": pcts(rec_wrong_words),
            "legacy_records_skipped": rec_legacy_skipped,
            "note": ("not available: ledger has no wrong_legal field (e358b9f7d wrong count is "
                     "against REF[n_act], not the CR legal-table quantity)") if rec_legacy_skipped else "",
        },
    }

    if pairs_tsv and shots_b_path and pairs_tsv.exists() and shots_b_path.exists():
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        import modes_rsr_pairs as RP
        pairs = load_tsv(pairs_tsv)
        recs_b = {r["trial"]: r for r in load_jsonl(shots_b_path)}

        cls_a, pool_a = [], []
        for r in recs_a:
            fl, _, _ = rsr_final_label(r, timing=timing)
            if fl in ("N", "T", "A", "F_alarm", "F_silent"):
                rc = dict(r, final_label=fl)
                cls_a.append(rc)
                if fl in ("N", "T", "A"):
                    pool_a.append(rc)

        bits = [RP.Bit(i, r, label_key="final_label") for i, r in enumerate(pool_a)]
        w_exact, total = RP.natural_weights(bits)

        k_fail, k_ev2_T, n_j, u_b, dropped = Counter(), Counter(), Counter(), Counter(), 0
        for p in pairs:
            if p["first_sem_n"].upper() in clause_i_dropped_sems or p["second_sem_n"].upper() in clause_i_dropped_sems:
                dropped += 1
                continue
            r = recs_b.get(p["pair"])
            cell = p["cell"]
            if not r or r.get("outcome") == "U":
                u_b[cell] += 1
                continue
            s0 = r["steps"][0]
            fl0, _, _ = rsr_final_label(s0, timing=timing)
            if fl0 == "U":
                # CR rule (v4p_v4_phase_b.py:101-107): step-0 hang/U makes the WHOLE trial U.
                u_b[cell] += 1
                continue
            s1 = r["steps"][1]
            fl1, _, _ = rsr_final_label(s1, timing=timing)
            if fl1 == "U":
                u_b[cell] += 1
                continue
            n_j[cell] += 1
            if fl1 in ("F_alarm", "F_silent"):
                k_fail[cell] += 1
            elif fl1 == "T":
                # CR rule: two-eviction recovery counts ONLY pairs ending in T with >=2 evicted stages!
                mask_b = int(s1["B"]["stat"]["mask"])
                if bin(mask_b).count("1") >= 2:
                    k_ev2_T[cell] += 1

        cells = list(RSR_CELLS)
        types = sorted({b.tkey for b in bits})
        tix = {t: i for i, t in enumerate(types)}
        rep = {}
        for b in bits:
            rep.setdefault(b.tkey, b)
        K = np.array([[cells.index(RP.cell_of(rep[ta], rep[tb])) for tb in types] for ta in types])
        nt = len(types)
        bit_t = np.array([tix[b.tkey] for b in bits])
        in_frame = defaultdict(list)
        for b in bits:
            in_frame[b.frame].append(b.i)
        sx = np.array([x for v in in_frame.values() for x in v for _y in v], dtype=np.int64)
        sy = np.array([y for v in in_frame.values() for _x in v for y in v], dtype=np.int64)
        s_flat = bit_t[sx] * nt + bit_t[sy]
        pos_in_cls = {r["sem_n"].upper(): i for i, r in enumerate(cls_a)}
        bit_c = np.array([pos_in_cls[b.sem_n] for b in bits], dtype=np.int64)
        is_F = np.array([r["final_label"] in ("F_alarm", "F_silent") for r in cls_a], dtype=np.float64)
        K_flat = K.ravel()

        def weights(m_bits):
            n_t = np.bincount(bit_t, weights=m_bits, minlength=nt)
            same = np.bincount(s_flat, weights=m_bits[sx] * m_bits[sy], minlength=nt * nt)
            C = np.outer(n_t, n_t).ravel() - same
            return np.bincount(K_flat, weights=C, minlength=len(cells))

        p_cell = np.array([k_fail[c] / n_j[c] if n_j[c] else 0.0 for c in cells])
        w_vec = np.array([w_exact[c] / total for c in cells])
        p_hat = float(np.dot(w_vec, p_cell))
        u_est = 1.0 - (1.0 - q) ** 2 + ((1.0 - q) ** 2) * p_hat

        rng = np.random.default_rng(seed)
        p_boot = np.empty(boot, dtype=np.float64)
        u_boot = np.empty(boot, dtype=np.float64)
        n_cls = len(cls_a)
        n_cell_arr = np.array([n_j[c] for c in cells], dtype=np.int64)
        for b_i in range(boot):
            cnt_c = rng.multinomial(n_cls, np.full(n_cls, 1.0 / n_cls))
            q_b = float(np.dot(cnt_c, is_F)) / n_cls
            w_b = weights(cnt_c[bit_c].astype(np.float64))
            tot_b = w_b.sum()
            w_b = w_b / tot_b if tot_b > 0 else w_vec
            r_b = np.array([rng.binomial(n_cell_arr[j], p_cell[j]) / n_cell_arr[j] if n_cell_arr[j] else 0.0
                            for j in range(len(cells))])
            pb = float(np.dot(w_b, r_b))
            p_boot[b_i] = pb
            u_boot[b_i] = 1.0 - (1.0 - q_b) ** 2 + ((1.0 - q_b) ** 2) * pb

        cell_rows = {}
        for c_name in cells:
            clo, chi = wilson(k_fail[c_name], n_j[c_name])
            cell_rows[c_name] = {
                "weight": w_exact[c_name] / total,
                "judged": n_j[c_name], "fail": k_fail[c_name], "recovered_2evict_T": k_ev2_T[c_name],
                "U": u_b[c_name], "rate": k_fail[c_name] / n_j[c_name] if n_j[c_name] else float("nan"),
                "ci95": [clo, chi],
            }
        out["phase_b"] = {
            "attempted": len(pairs), "dropped_clause_i": dropped,
            "judged": sum(n_j.values()), "U": sum(u_b.values()),
            "recovered_2evict_T_total": sum(k_ev2_T.values()),
            "p_hat": p_hat, "p_hat_ci95": [float(np.percentile(p_boot, 2.5)), float(np.percentile(p_boot, 97.5))],
            "u": u_est, "u_ci95": [float(np.percentile(u_boot, 2.5)), float(np.percentile(u_boot, 97.5))],
            "cells": cell_rows,
        }
    return out


if __name__ == "__main__":
    print("modes_stats_paper (CR-aligned) loaded OK")

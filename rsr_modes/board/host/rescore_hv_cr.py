#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Offline CR-rule re-scoring of original HV results (lab @ 1686584b5) vs HV_review.md §2.

Reads original immutable ledgers READ-ONLY, applies exact CR rules (make_numbers_v4.py &
tolerance_v4.py), outputs side-by-side comparison (original HV rule vs CR rule) and per-shot
reclassification table, and optionally incorporates the 5-target re-run verification records
for the §3.2 LEGAL_TABLES shots (00219, 01348, 04229, rsrhvb_157, rsrhvb_293).
"""
from __future__ import annotations

import argparse
import csv
import gzip
import json
import sys
from collections import Counter
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import modes_stats_paper as SP  # noqa: E402
import modes_rsr_pairs as RP    # noqa: E402


def read_jsonl_any(p: Path):
    if p.suffix == ".gz":
        lines = gzip.decompress(p.read_bytes()).decode("utf-8").splitlines()
    else:
        lines = p.read_text(encoding="utf-8").splitlines()
    return [json.loads(ln) for ln in lines if ln.strip()]


def load_d_tail(stim_meta_path: Path) -> dict[int, int]:
    meta = json.loads(stim_meta_path.read_text(encoding="utf-8"))
    if meta.get("D_tail"):
        return {int(k): int(v) for k, v in meta["D_tail"].items()}
    # Compute from binary refs if legacy meta lacks D_tail
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import modes_board_lib as L
    sr = L.ModeStimRef(meta["mode"], "lat15", stim_dir=stim_meta_path.parent)
    return dict(sr.D_tail)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--hv-runs", required=True, help="Original HV runs dir (read-only)")
    ap.add_argument("--stim-meta", required=True, help="HV meta JSON for D_tail")
    ap.add_argument("--rerun-5-a", default="", help="Optional Phase A 3-target re-run shots.jsonl")
    ap.add_argument("--rerun-5-b", default="", help="Optional Phase B 2-pair re-run trials.jsonl")
    ap.add_argument("--out", required=True)
    a = ap.parse_args()

    R = Path(a.hv_runs)
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    d_tail = load_d_tail(Path(a.stim_meta))

    cu = json.loads((R / "census_unp/targets/census_summary.json").read_text())
    cr = json.loads((R / "census_rsr/targets/census_summary.json").read_text())
    n_unp = int(cu["functional_pool_ebits"])
    n_rsr = int(cr["functional_pool_ebits"])

    # Load optional 5-target re-run confirmations (used ONLY to supply legal-table wrong_legal
    # for the 5 shots whose raw outputs weren't stored in original results, keeping original untouched!)
    rerun_a = {}
    if a.rerun_5_a and Path(a.rerun_5_a).is_file():
        for r in read_jsonl_any(Path(a.rerun_5_a)):
            rerun_a[r["shot"]] = r
    rerun_b = {}
    if a.rerun_5_b and Path(a.rerun_5_b).is_file():
        for r in read_jsonl_any(Path(a.rerun_5_b)):
            rerun_b[r["trial"]] = r

    # ---- 1. Unp-HV (CR tolerance_v4.py) ----
    unp_res = SP.analyze_unp(R / "phase_a_unp/shots.jsonl", n_pop=n_unp)

    # ---- 2. RSR-HV Phase A: side-by-side per-shot table (original vs CR offline vs CR+rerun5) ----
    rsr_a = read_jsonl_any(R / "phase_a_rsr/shots.jsonl")
    shot_rows = []
    # Build two views:
    #   (i) strictly from original ledger (HANG->U; Clause i uses recorded A/B wrong since raw absent)
    #   (ii) full CR rule (substituting LEGAL_TABLES wrong_legal from the 3 re-run shots 00219/01348/04229)
    cr_ledger_only_recs = []
    cr_full_recs = []
    for r in rsr_a:
        orig_lbl = r.get("final_label", r.get("label"))
        r_lo = json.loads(json.dumps(r))
        fl_lo, ci_lo, m_lo = SP.rsr_final_label(r_lo)
        r_lo["cr_label"] = fl_lo
        cr_ledger_only_recs.append(r_lo)

        r_full = json.loads(json.dumps(r))
        used_rerun = False
        if r["shot"] in rerun_a:
            rr = rerun_a[r["shot"]]
            for tag in ("A", "B"):
                if tag in rr and tag in r_full:
                    r_full[tag]["wrong_legal"] = rr[tag]["wrong_legal"]
                    r_full[tag]["last_wrong"] = rr[tag]["last_wrong"]
            used_rerun = True
        fl_f, ci_f, m_f = SP.rsr_final_label(r_full)
        r_full["cr_label"] = fl_f
        cr_full_recs.append(r_full)

        if orig_lbl != fl_lo or orig_lbl != fl_f or used_rerun:
            shot_rows.append({
                "shot": r["shot"], "sem_n": r["sem_n"], "group": r.get("group", "-"),
                "orig_raw_label": r.get("label", "-"),
                "orig_final_label": orig_lbl,
                "cr_ledger_only_label": fl_lo,
                "cr_full_label": fl_f,
                "used_rerun": int(used_rerun),
                "A_n_out": r.get("A", {}).get("n_out", -1),
                "B_n_out": r.get("B", {}).get("n_out", -1),
                "A_wrong_orig": r.get("A", {}).get("wrong", -1),
                "A_wrong_legal_rerun": r_full.get("A", {}).get("wrong_legal", -1) if used_rerun else -1,
                "ci_full": ci_f, "margin_full": "" if m_f is None else m_f,
            })

    # Write temporary augmented jsonl in out/ so SP.analyze_rsr runs verbatim without mutating original
    aug_a = out / "_tmp_rsr_a_cr_full.jsonl"
    aug_a.write_text("\n".join(json.dumps(r) for r in cr_full_recs) + "\n", encoding="utf-8")

    rsr_b_orig = read_jsonl_any(R / "phase_b_rsr/run/trials.jsonl")
    cr_b_recs = []
    pair_diffs = []
    for r in rsr_b_orig:
        rf = json.loads(json.dumps(r))
        orig_out = r.get("outcome", "U")
        used_rr = False
        if r["trial"] in rerun_b:
            rr = rerun_b[r["trial"]]
            for si in (0, 1):
                for tag in ("A", "B"):
                    rf["steps"][si][tag]["wrong_legal"] = rr["steps"][si][tag]["wrong_legal"]
                    rf["steps"][si][tag]["last_wrong"] = rr["steps"][si][tag]["last_wrong"]
            used_rr = True
        fl1, ci1, m1 = SP.rsr_final_label(rf["steps"][1]) if rf.get("steps") else ("U", "U", None)
        if orig_out != fl1 or used_rr:
            pair_diffs.append({
                "trial": r["trial"], "cell": r["cell"],
                "orig_outcome": orig_out, "cr_outcome": fl1,
                "used_rerun": int(used_rr),
                "s1A_n_out": rf["steps"][1]["A"]["n_out"] if rf.get("steps") else -1,
                "s1B_n_out": rf["steps"][1]["B"]["n_out"] if rf.get("steps") else -1,
                "s1A_wrong_legal": rf["steps"][1]["A"].get("wrong_legal", -1) if used_rr else -1,
            })
        cr_b_recs.append(rf)
    aug_b = out / "_tmp_rsr_b_cr_full.jsonl"
    aug_b.write_text("\n".join(json.dumps(r) for r in cr_b_recs) + "\n", encoding="utf-8")

    # Run SP.analyze_rsr on BOTH ledger-only and CR-full (with 5-target legal confirmation)
    rsr_cr_lo = SP.analyze_rsr(
        R / "phase_a_rsr/shots.jsonl", n_pop=n_rsr, d_tail=d_tail,
        pairs_tsv=R / "phase_b_rsr/pairs/phase_b_pairs.tsv",
        shots_b_path=R / "phase_b_rsr/run/trials.jsonl",
        boot=10000, seed=20261207,
    )
    rsr_cr_full = SP.analyze_rsr(
        aug_a, n_pop=n_rsr, d_tail=d_tail,
        pairs_tsv=R / "phase_b_rsr/pairs/phase_b_pairs.tsv",
        shots_b_path=aug_b,
        boot=10000, seed=20261207,
    )
    aug_a.unlink(missing_ok=True)
    aug_b.unlink(missing_ok=True)

    # Save per-shot diff TSVs & summary JSON
    if shot_rows:
        with (out / "rsr_phase_a_reclass_vs_orig.tsv").open("w", encoding="utf-8", newline="\n") as f:
            w = csv.DictWriter(f, fieldnames=list(shot_rows[0].keys()), delimiter="\t")
            w.writeheader()
            w.writerows(shot_rows)
    if pair_diffs:
        with (out / "rsr_phase_b_reclass_vs_orig.tsv").open("w", encoding="utf-8", newline="\n") as f:
            w = csv.DictWriter(f, fieldnames=list(pair_diffs[0].keys()), delimiter="\t")
            w.writeheader()
            w.writerows(pair_diffs)

    summary = {
        "unp_cr": unp_res,
        "rsr_cr_ledger_only": rsr_cr_lo,
        "rsr_cr_full": rsr_cr_full,
        "phase_a_diff_count": len(shot_rows),
        "phase_b_diff_count": len(pair_diffs),
    }
    (out / "hv_rescore_cr.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")

    print("=== HV OFFLINE CR RE-SCORE SUMMARY ===")
    print(f"Unp-HV: valid={unp_res['valid']} U={unp_res['U']} F={unp_res['F']} q={100*unp_res['q']:.3f}% "
          f"E=1:{100*unp_res['tolerance_curve']['1']['rate']:.2f}% E=32:{100*unp_res['tolerance_curve']['32']['rate']:.2f}%")
    for tag, d in (("RSR CR (ledger-only)", rsr_cr_lo), ("RSR CR (full w/ 5-target legal)", rsr_cr_full)):
        pb = d["phase_b"]
        print(f"{tag}: valid={d['valid']} U={d['U']} (hang={d['n_hang']}) "
              f"N={d['N']} T={d['T']} A={d['A']} Fal={d['F_alarm']} Fsi={d['F_silent']} "
              f"q={100*d['q']:.3f}% (with_hang={100*d['q_with_hang']:.3f}%) sigma={d['sigma']:.1f}")
        print(f"  Phase B: judged={pb['judged']} U={pb['U']} TT-far={pb['cells']['TT-far']['fail']}/{pb['cells']['TT-far']['judged']} "
              f"2evict_T={pb['recovered_2evict_T_total']} p_hat={100*pb['p_hat']:.3f}% u={100*pb['u']:.3f}%")
        print(f"  Throughput: {100*d['throughput']['effective_throughput']:.2f}% (mode_notready_N={d['throughput']['mode_notready_N']})")
        print(f"  Tol E=1/2/3/32/1024: " + " / ".join(f"{100*d['tolerance_curve'][str(e)]['rate']:.2f}%" for e in (1,2,3,32,1024)))
    print(f"Wrote {out / 'hv_rescore_cr.json'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

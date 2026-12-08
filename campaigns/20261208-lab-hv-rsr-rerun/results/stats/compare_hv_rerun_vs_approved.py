#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Compare the HV RSR phase-A rerun ledger with the approved HV ledger.

Both ledgers are re-labelled offline with the same committed
modes_stats_paper.rsr_final_label implementation; stored final_label fields are
kept only as auxiliary evidence and are not used for the comparison labels.
"""
from __future__ import annotations

import argparse
import csv
import gzip
import hashlib
import json
import sys
from collections import Counter
from pathlib import Path

LABELS = ("N", "T", "A", "F_alarm", "F_silent", "U")
F_LABELS = ("F_alarm", "F_silent")


def load_jsonl(path: Path) -> list[dict]:
    if path.suffix == ".gz":
        text = gzip.decompress(path.read_bytes()).decode("utf-8")
    else:
        text = path.read_text(encoding="utf-8")
    return [json.loads(ln) for ln in text.splitlines() if ln.strip()]


def input_evidence(path: Path) -> dict:
    raw = path.read_bytes()
    out = {"path": str(path), "sha256": hashlib.sha256(raw).hexdigest(), "bytes": len(raw)}
    if path.suffix == ".gz":
        out["decompressed_sha256"] = hashlib.sha256(gzip.decompress(raw)).hexdigest()
    return out


def q_sigma(recs: list[dict], labels: dict[str, str], n_pop: int) -> dict:
    n = len(recs)
    u = sum(1 for r in recs if labels[r["shot"]] == "U")
    f = sum(1 for r in recs if labels[r["shot"]] in F_LABELS)
    valid = n - u
    q = f / valid if valid else float("nan")
    return {
        "attempted": n,
        "valid": valid,
        "U": u,
        "F": f,
        "q": q,
        "q_percent": q * 100.0,
        "sigma": q * n_pop,
    }


def compact_run(run: dict | None, prefix: str, out: dict) -> None:
    run = run if isinstance(run, dict) else {}
    for key in ("n_out", "n_expected", "n_act", "wrong", "wrong_legal", "wrong_nact",
                "first_wrong", "last_wrong", "tail_bad", "tail_maxerr", "diff_ref12", "crc_ok", "hang"):
        out[f"{prefix}_{key}"] = run.get(key)
    stat = run.get("stat") if isinstance(run.get("stat"), dict) else {}
    for key in ("mask", "mis", "notready", "nevents", "alarm", "roving"):
        out[f"{prefix}_stat_{key}"] = stat.get(key)


def side_info(r: dict, fl: str, ci: str, margin, sp) -> dict:
    a_run = r.get("A") if isinstance(r.get("A"), dict) else {}
    b_run = r.get("B") if isinstance(r.get("B"), dict) else {}
    if fl == "U":
        if sp.is_rsr_hang(r):
            computed_reason = f"hang n_out_A={a_run.get('n_out')} n_out_B={b_run.get('n_out')}"
        elif r.get("u_step") or r.get("u_reason"):
            computed_reason = f"{r.get('u_step', '')}: {r.get('u_reason', '')}".strip(": ")
        else:
            computed_reason = "U"
    elif fl in F_LABELS:
        xruns = "+".join(sp.rsr_rule_x_runs(r))
        if xruns and ci and str(ci).startswith("ruleX"):
            computed_reason = f"ruleX:{xruns}"
        elif ci and ci != "pass":
            computed_reason = str(ci)
        elif r.get("label") in F_LABELS:
            computed_reason = f"raw {r.get('label')} tail_bad_B={b_run.get('tail_bad')} alarm_B={(b_run.get('stat') or {}).get('alarm')}"
        else:
            computed_reason = "F"
    else:
        computed_reason = str(ci)
    out = {
        "shot": r.get("shot"),
        "sem_n": r.get("sem_n"),
        "group": r.get("group", "-"),
        "class": r.get("class", "-"),
        "raw_label": r.get("label"),
        "computed_final_label": fl,
        "computed_reason": computed_reason,
        "computed_clause_i": ci,
        "computed_clause_i_margin": margin,
        "stored_final_label": r.get("final_label"),
        "stored_clause_i": r.get("clause_i"),
        "stored_clause_i_margin": r.get("clause_i_margin"),
        "u_step": r.get("u_step", ""),
        "u_reason": r.get("u_reason", ""),
        "alarm_why": r.get("alarm_why", ""),
        "hang_field": r.get("hang"),
        "is_rsr_hang": sp.is_rsr_hang(r),
        "rulex_runs": "+".join(sp.rsr_rule_x_runs(r)),
        "bad": r.get("bad"),
        "removed": r.get("removed"),
        "repair_clean": r.get("repair_clean"),
        "post_health": r.get("post_health"),
        "reprogram": r.get("reprogram"),
    }
    compact_run(r.get("A"), "A", out)
    compact_run(r.get("B"), "B", out)
    return out


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--approved", required=True, type=Path)
    ap.add_argument("--rerun", required=True, type=Path)
    ap.add_argument("--code-dir", required=True, type=Path,
                    help="directory containing modes_stats_paper.py (the exact same code labels both ledgers)")
    ap.add_argument("--out-prefix", required=True, type=Path)
    ap.add_argument("--n-pop", type=int, default=479503)
    a = ap.parse_args()

    sys.path.insert(0, str(a.code_dir.resolve()))
    import modes_stats_paper as SP  # noqa: E402

    approved = load_jsonl(a.approved)
    rerun = load_jsonl(a.rerun)
    app_by = {r["shot"]: r for r in approved}
    rer_by = {r["shot"]: r for r in rerun}
    app_shots = [r["shot"] for r in approved]
    rer_shots = [r["shot"] for r in rerun]

    labels_app, labels_rer = {}, {}
    infos_app, infos_rer = {}, {}
    detail_app, detail_rer = {}, {}
    ci_map_app, ci_map_rer = {}, {}
    for r in approved:
        fl, ci, margin = SP.rsr_final_label(r)
        labels_app[r["shot"]] = fl
        ci_map_app[r["shot"]] = (ci, margin)
        detail_app[r["shot"]] = side_info(r, fl, ci, margin, SP)
    for r in rerun:
        fl, ci, margin = SP.rsr_final_label(r)
        labels_rer[r["shot"]] = fl
        ci_map_rer[r["shot"]] = (ci, margin)
        detail_rer[r["shot"]] = side_info(r, fl, ci, margin, SP)

    common = sorted(set(app_by) & set(rer_by), key=lambda s: app_shots.index(s) if s in app_shots else 10**9)
    matrix = {ra: {rr: 0 for rr in LABELS} for ra in LABELS}
    for shot in common:
        matrix[labels_app[shot]][labels_rer[shot]] += 1

    both_nonu = [s for s in common if labels_app[s] != "U" and labels_rer[s] != "U"]
    agree = [s for s in both_nonu if labels_app[s] == labels_rer[s]]
    all_diff = [s for s in common if labels_app[s] != labels_rer[s]]
    f_nonf_diff = [s for s in common
                   if (labels_app[s] in F_LABELS) != (labels_rer[s] in F_LABELS)]

    def diff_entry(shot: str) -> dict:
        return {
            "shot": shot,
            "approved": detail_app[shot],
            "rerun": detail_rer[shot],
        }

    q_app = q_sigma(approved, labels_app, a.n_pop)
    q_rer = q_sigma(rerun, labels_rer, a.n_pop)
    counts_app = Counter(labels_app.values())
    counts_rer = Counter(labels_rer.values())

    result = {
        "labels": list(LABELS),
        "orientation": "rows=approved final labels recomputed by modes_stats_paper.rsr_final_label; columns=rerun final labels recomputed by the same function",
        "inputs": {
            "approved": input_evidence(a.approved),
            "rerun": input_evidence(a.rerun),
            "code_dir": str(a.code_dir),
            "n_pop": a.n_pop,
        },
        "shot_checks": {
            "approved_records": len(approved),
            "rerun_records": len(rerun),
            "common_shots": len(common),
            "missing_in_rerun": sorted(set(app_by) - set(rer_by)),
            "extra_in_rerun": sorted(set(rer_by) - set(app_by)),
            "same_order": app_shots == rer_shots,
        },
        "label_counts": {
            "approved": {k: counts_app.get(k, 0) for k in LABELS},
            "rerun": {k: counts_rer.get(k, 0) for k in LABELS},
        },
        "contingency_6x6": matrix,
        "agreement": {
            "both_nonU_denominator": len(both_nonu),
            "same_final_label": len(agree),
            "rate": len(agree) / len(both_nonu) if both_nonu else float("nan"),
            "all_label_differences": len(all_diff),
        },
        "f_nonf_differences": {
            "count": len(f_nonf_diff),
            "shots": [diff_entry(s) for s in f_nonf_diff],
        },
        "all_label_difference_shots": [diff_entry(s) for s in all_diff],
        "q_sigma": {
            "approved_recomputed": q_app,
            "rerun": q_rer,
            "approved_reference_values": {"q_percent": 0.2606, "sigma": 1249.7},
        },
    }

    prefix = a.out_prefix
    prefix.parent.mkdir(parents=True, exist_ok=True)
    Path(str(prefix) + ".json").write_text(json.dumps(result, indent=2, sort_keys=True) + "\n", encoding="utf-8")

    with open(str(prefix) + "_matrix.tsv", "w", encoding="utf-8", newline="") as f:
        w = csv.writer(f, delimiter="\t")
        w.writerow(["approved\\rerun", *LABELS])
        for ra in LABELS:
            w.writerow([ra, *[matrix[ra][rr] for rr in LABELS]])

    flat_keys = [
        "shot", "sem_n", "group", "class", "raw_label", "computed_final_label",
        "computed_reason", "computed_clause_i", "computed_clause_i_margin", "stored_final_label",
        "u_step", "u_reason", "alarm_why", "hang_field", "is_rsr_hang", "rulex_runs",
        "A_n_out", "A_n_expected", "A_wrong", "A_wrong_legal", "A_wrong_nact", "A_last_wrong", "A_tail_bad", "A_stat_mask", "A_stat_alarm",
        "B_n_out", "B_n_expected", "B_wrong", "B_wrong_legal", "B_wrong_nact", "B_last_wrong", "B_tail_bad", "B_stat_mask", "B_stat_alarm",
    ]

    def write_flat(path: str, shots: list[str]) -> None:
        with open(path, "w", encoding="utf-8", newline="") as f:
            w = csv.writer(f, delimiter="\t")
            w.writerow(["shot", "side", *flat_keys[1:]])
            for s in shots:
                for side, det in (("approved", detail_app[s]), ("rerun", detail_rer[s])):
                    w.writerow([s, side, *[det.get(k) for k in flat_keys[1:]]])

    write_flat(str(prefix) + "_f_nonf_diffs.tsv", f_nonf_diff)
    write_flat(str(prefix) + "_all_label_diffs.tsv", all_diff)

    md = [
        "# HV RSR rerun vs approved ledger comparison",
        "",
        f"- orientation: {result['orientation']}",
        f"- common shots: {len(common)}; same order: {app_shots == rer_shots}",
        f"- approved labels: {dict((k, counts_app.get(k, 0)) for k in LABELS)}",
        f"- rerun labels: {dict((k, counts_rer.get(k, 0)) for k in LABELS)}",
        f"- both-non-U agreement: {len(agree)}/{len(both_nonu)} = {result['agreement']['rate']:.9f}",
        f"- all final-label differences: {len(all_diff)}",
        f"- F/non-F differences: {len(f_nonf_diff)}",
        f"- approved q: {q_app['q_percent']:.6f}% sigma {q_app['sigma']:.3f} (reference 0.2606%, 1249.7)",
        f"- rerun q: {q_rer['q_percent']:.6f}% sigma {q_rer['sigma']:.3f}",
        "",
        "## 6x6 contingency (rows approved, columns rerun)",
        "",
        "| approved\\rerun | " + " | ".join(LABELS) + " |",
        "|---" * (len(LABELS) + 1) + "|",
    ]
    for ra in LABELS:
        md.append("| " + ra + " | " + " | ".join(str(matrix[ra][rr]) for rr in LABELS) + " |")
    md += ["", "## F/non-F differing shots", ""]
    if f_nonf_diff:
        md.append("| shot | group | approved label / clause / reason | rerun label / clause / reason |")
        md.append("|---|---|---|---|")
        for s in f_nonf_diff:
            da, dr = detail_app[s], detail_rer[s]
            def fmt(d):
                reason = d.get("computed_reason") or d.get("computed_clause_i") or ""
                return f"{d.get('computed_final_label')} / {d.get('computed_clause_i')} / {reason}"
            md.append(f"| {s} | {da.get('group')} | {fmt(da)} | {fmt(dr)} |")
    else:
        md.append("none")
    Path(str(prefix) + ".md").write_text("\n".join(md) + "\n", encoding="utf-8")

    print(f"COMPARE wrote {prefix}.json common={len(common)} agree_nonU={len(agree)}/{len(both_nonu)} "
          f"all_diff={len(all_diff)} f_nonf_diff={len(f_nonf_diff)} rerun_q_percent={q_rer['q_percent']:.6f}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

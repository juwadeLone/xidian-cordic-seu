#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Integrity checks for the 20261208 HV RSR phase-A rerun ledger."""
from __future__ import annotations

import argparse
import csv
import gzip
import json
import sys
from collections import Counter
from pathlib import Path


def load_jsonl(path: Path):
    return [json.loads(ln) for ln in path.read_text(encoding="utf-8").splitlines() if ln.strip()]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--targets", required=True, type=Path)
    ap.add_argument("--shots", required=True, type=Path)
    ap.add_argument("--sparse", required=True, type=Path)
    ap.add_argument("--output", required=True, type=Path)
    a = ap.parse_args()

    with a.targets.open(encoding="utf-8", newline="") as f:
        targets = list(csv.DictReader(f, delimiter="\t"))
    recs = load_jsonl(a.shots)

    tshots = [t["shot"] for t in targets]
    rshots = [r.get("shot") for r in recs]
    tby = {t["shot"]: t for t in targets}
    counts = Counter(r.get("final_label", r.get("label", "?")) for r in recs)
    raw_counts = Counter(r.get("label", "?") for r in recs)

    missing_wrong_legal = []
    missing_core = []
    target_field_mismatch = []
    for r in recs:
        shot = r.get("shot")
        t = tby.get(shot, {})
        for k in ("idx", "sem_n", "group", "class", "iter"):
            if k in t and str(r.get(k)) != str(t.get(k)):
                target_field_mismatch.append({"shot": shot, "field": k, "target": t.get(k), "record": r.get(k)})
        if r.get("final_label") != "U":
            for side in ("A", "B"):
                run = r.get(side)
                if not isinstance(run, dict) or "wrong_legal" not in run:
                    missing_wrong_legal.append({"shot": shot, "side": side})
                for key in ("n_out", "n_expected", "n_act", "wrong", "wrong_legal", "tail_bad", "stat", "events", "summary"):
                    if not isinstance(run, dict) or key not in run:
                        missing_core.append({"shot": shot, "side": side, "key": key})

    max_consec_u = cur = 0
    u_rows = []
    for r in recs:
        if r.get("final_label") == "U":
            cur += 1
            u_rows.append({
                "shot": r.get("shot"), "idx": r.get("idx"), "u_step": r.get("u_step", ""),
                "u_reason": r.get("u_reason", ""), "reprogram": r.get("reprogram"),
                "n_out_A": (r.get("A") or {}).get("n_out"), "n_out_B": (r.get("B") or {}).get("n_out"),
            })
        else:
            cur = 0
        max_consec_u = max(max_consec_u, cur)

    sparse = {"path": str(a.sparse), "read_ok": False, "records": 0, "total_diff_entries": 0, "error": ""}
    sparse_shots = []
    try:
        with gzip.open(a.sparse, "rt", encoding="utf-8") as f:
            for ln in f:
                if not ln.strip():
                    continue
                sr = json.loads(ln)
                sparse["records"] += 1
                sparse_shots.append(sr.get("shot"))
                for side in ("A", "B"):
                    if isinstance(sr.get(side), dict):
                        sparse["total_diff_entries"] += len(sr[side].get("diffs", []))
        sparse["read_ok"] = True
    except Exception as exc:  # report, do not hide
        sparse["error"] = f"{type(exc).__name__}: {exc}"

    elapsed = [float(r.get("elapsed_s", 0.0)) for r in recs]
    reprog = [r.get("shot") for r in recs if r.get("reprogram")]
    post_health_fail = [r.get("shot") for r in recs if r.get("post_health") is False]
    repair_unclean = [r.get("shot") for r in recs if r.get("repair_clean") is False]

    checks = {
        "record_count_is_5000": len(recs) == 5000,
        "target_count_is_5000": len(targets) == 5000,
        "shot_order_exact": rshots == tshots,
        "unique_shots": len(set(rshots)) == len(rshots),
        "no_missing_wrong_legal_nonU": not missing_wrong_legal,
        "no_missing_core_fields": not missing_core,
        "target_fields_match": not target_field_mismatch,
        "sparse_gzip_read_ok": sparse["read_ok"],
        "u_total_not_over_50": counts.get("U", 0) <= 50,
        "max_consecutive_U_below_3": max_consec_u < 3,
    }
    out = {
        "inputs": {"targets": str(a.targets), "shots": str(a.shots), "sparse": str(a.sparse)},
        "records": len(recs),
        "targets": len(targets),
        "final_label_counts": {k: counts.get(k, 0) for k in ("N", "T", "A", "F_alarm", "F_silent", "U")},
        "raw_label_counts": dict(raw_counts),
        "missing_wrong_legal_nonU": missing_wrong_legal,
        "missing_core_fields": missing_core,
        "target_field_mismatch": target_field_mismatch,
        "U": {"total": counts.get("U", 0), "max_consecutive": max_consec_u, "rows": u_rows},
        "sparse": sparse,
        "sparse_records_without_diff_entry_note": "records are written only when A or B sparse diffs is non-empty (modes_inject_rsr.py)",
        "elapsed_seconds": {
            "sum": sum(elapsed), "mean": sum(elapsed) / len(elapsed) if elapsed else None,
            "max": max(elapsed) if elapsed else None,
        },
        "reprogram_records": reprog,
        "post_health_fail_records": post_health_fail,
        "repair_unclean_records": repair_unclean,
        "checks": checks,
        "ok": all(checks.values()),
    }
    a.output.parent.mkdir(parents=True, exist_ok=True)
    a.output.write_text(json.dumps(out, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(f"VALIDATE_HV_RERUN ok={out['ok']} records={len(recs)} U={counts.get('U', 0)} sparse_records={sparse['records']}")
    return 0 if out["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""CR-aligned accelerated persistent-session Phase A (5,000 single upsets) runner for Unprotected builds.

Aligned with HV_review.md §6 & TASK_fix.md §2:
  - Post-repair health runs the FULL stimulus image (100% of all valid vectors!).
  - Checks SEM idle + essential/uncorrectable flags before & after the injected run and after I/N.
  - Saves lossless sparse output diffs vs REF[12] to <out>/sparse_diffs.jsonl.gz.
  - Records exact `u_step` on every U shot; stops if 3 consecutive U or total U > 50 (1%).
"""
from __future__ import annotations

import argparse
import csv
import json
import sys
import time
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import modes_board_lib as L  # noqa: E402


def load_targets(path: Path):
    with open(path, encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f, delimiter="\t"))


def load_done(jsonl_path: Path):
    done = {}
    if jsonl_path.exists():
        for ln in jsonl_path.read_text(encoding="utf-8").splitlines():
            if ln.strip():
                r = json.loads(ln)
                done[r["shot"]] = r
    return done


def init_session(port: str, udp_iface: str, usr_hex: str, sr: L.ModeStimRef) -> L.FastModeBoard:
    fb = L.FastModeBoard(port, udp_iface, rsr=False)
    ping = fb.b.ping()
    if str(ping["usr_access"]).lower() != usr_hex.lower():
        fb.close()
        raise L.StopCampaign(f"USR_ACCESS mismatch got={ping['usr_access']} exp={usr_hex}")
    fb.ensure_obs_clean()
    fb.configure_net()
    fb.load_stim_verified(sr.words)
    # Full-image clean sanity check on session init / after volatile reload
    s = fb.b.run(0, sr.n_slots, 0, 1, L.DRAIN_LAT14)
    raw, _ = fb.read_out(s["out_words"])
    ev = sr.eval_static_run(raw, s)
    if not ev["ok"]:
        fb.close()
        raise L.StopCampaign(f"Session init full-image health FAIL: {ev}")
    return fb


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--mode", required=True)
    ap.add_argument("--usr", required=True)
    ap.add_argument("--targets", required=True)
    ap.add_argument("--bit", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--stim-dir", default="")
    ap.add_argument("--port", default="/dev/ttyACM0")
    ap.add_argument("--udp-iface", default="enp4s0")
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()

    out_dir = Path(a.out)
    out_dir.mkdir(parents=True, exist_ok=True)
    jsonl_p = out_dir / "shots.jsonl"
    bit_p = Path(a.bit)

    sr = L.ModeStimRef(a.mode, "lat14", stim_dir=Path(a.stim_dir) if a.stim_dir else None)
    targets = load_targets(Path(a.targets))
    if a.limit > 0:
        targets = targets[:a.limit]
    done = load_done(jsonl_p)
    counts = Counter(r["label"] for r in done.values())
    consec_u = 0
    reprog_cnt = 0
    max_u = 50  # TASK_fix.md §6 hard stop: U > 50 (1%)

    fb = init_session(a.port, a.udp_iface, a.usr, sr)
    spw = L.SparseDiffWriter(out_dir / "sparse_diffs.jsonl.gz")
    t_campaign = time.monotonic()
    n_run = 0
    try:
        with jsonl_p.open("a", encoding="utf-8") as jf:
            for t in targets:
                shot = t["shot"]
                if shot in done:
                    continue
                sem_n = t["sem_n"].upper()
                t0 = time.monotonic()
                rec = {
                    "idx": int(t["idx"]), "shot": shot, "sem_n": sem_n,
                    "group": t.get("group", t.get("subclass", "-")),
                    "subclass": t.get("subclass", "-"),
                    "class": t.get("class", "-"),
                    "stage": t.get("stage", "-"),
                    "iter": t.get("iter", "-"),
                    "utc": L.utc_now(),
                    "reprogram": False,
                }
                need_reprog = False
                cur_step = "pre_obs"
                try:
                    fb.ensure_obs_clean(step="pre_obs")
                    cur_step = "inject"
                    fb.sem_inject_bit(sem_n, step_prefix="inject")
                    cur_step = "sem_idle_before_run"
                    fb.assert_sem_idle("sem_idle_before_run")

                    cur_step = "run_1"
                    s1 = fb.b.run(0, sr.n_slots, 0, 1, L.DRAIN_LAT14)
                    raw1, u1 = fb.read_out(s1["out_words"])
                    ev1, sp1 = sr.eval_static_run(raw1, s1, return_sparse=True)

                    cur_step = "sem_idle_after_run"
                    fb.assert_sem_idle("sem_idle_after_run")

                    cur_step = "repair"
                    rep = fb.sem_repair_bits([sem_n])

                    cur_step = "post_health"
                    # CR-aligned: FULL stimulus image post-repair health!
                    sh = fb.b.run(0, sr.n_slots, 0, 1, L.DRAIN_LAT14)
                    rawh, _ = fb.read_out(sh["out_words"])
                    evh = sr.eval_static_run(rawh, sh)
                    post_ok = evh["ok"] and L.obs_clean(fb.b.status().status())

                    rec.update(ev1)
                    rec["udp"] = u1
                    rec["repair_clean"] = rep["clean"]
                    rec["repair_o"] = rep["o_txt"]
                    rec["post_ok"] = post_ok
                    if sp1 and sp1["diffs"]:
                        spw.write({"shot": shot, "sem_n": sem_n, "run": sp1})

                    if not rep["clean"] or not post_ok:
                        rec["label"] = "U"
                        rec["u_step"] = "repair" if not rep["clean"] else "post_health"
                        rec["u_reason"] = "repair_unclean" if not rep["clean"] else "post_health_fail"
                        need_reprog = True
                    else:
                        rec["label"] = "N" if ev1["ok"] else "F"
                        rec["u_step"] = ""
                        rec["u_reason"] = ""
                except L.ReprogramNeeded as exc:
                    rec["label"] = "U"
                    rec["u_step"] = exc.step
                    rec["u_reason"] = str(exc)[:200]
                    rec["ok"] = False
                    need_reprog = True
                except (L.BoardError, TimeoutError, OSError) as exc:
                    rec["label"] = "U"
                    rec["u_step"] = cur_step
                    rec["u_reason"] = str(exc)[:200]
                    rec["ok"] = False
                    need_reprog = True

                if need_reprog:
                    reprog_cnt += 1
                    rec["reprogram"] = True
                    fb.close()
                    L.reprogram_volatile(bit_p, out_dir / f"reprog_{reprog_cnt}_{shot}.log")
                    fb = init_session(a.port, a.udp_iface, a.usr, sr)

                rec["shot_s"] = round(time.monotonic() - t0, 3)
                jf.write(json.dumps(rec) + "\n")
                jf.flush()
                done[shot] = rec
                counts[rec["label"]] += 1
                n_run += 1

                if rec["label"] == "U":
                    consec_u += 1
                    if consec_u >= 3 or counts["U"] > max_u:
                        raise L.StopCampaign(f"U threshold exceeded: consec_u={consec_u} total_U={counts['U']}")
                else:
                    consec_u = 0

                if len(done) % 200 == 0 or len(done) == len(targets):
                    dt = time.monotonic() - t_campaign
                    rate = n_run / dt if dt > 0 else 0.0
                    print(f"UNP {a.mode} {len(done)}/{len(targets)} "
                          f"N={counts['N']} F={counts['F']} U={counts['U']} "
                          f"rate={rate:.2f}/s ({1/rate if rate else 0:.2f}s/shot)", flush=True)
    finally:
        spw.close()
        fb.close()

    print(f"UNP_PHASE_A {a.mode} DONE total={len(done)} counts={dict(counts)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

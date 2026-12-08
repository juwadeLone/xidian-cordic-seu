#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""CR-aligned accelerated persistent-session Phase A (5,000 singles) & Phase B (800 pairs) runner for TMR-D.

Aligned with HV_review.md §6 & TASK_fix.md §2:
  - Post-repair health runs the FULL stimulus image (100% of valid vectors!) AND verifies TMR_STAT.
  - Checks SEM idle + essential/uncorrectable flags before & after every injected run and after I/N.
  - Saves lossless sparse output diffs vs REF[12] to <out>/sparse_diffs.jsonl.gz.
  - Records exact `u_step` on every U; stops if 3 consecutive U or total U > 50 (Phase A) / 20 (Phase B).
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


def load_tsv(path: Path):
    with open(path, encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f, delimiter="\t"))


def load_done(jsonl_path: Path, key: str):
    done = {}
    if jsonl_path.exists():
        for ln in jsonl_path.read_text(encoding="utf-8").splitlines():
            if ln.strip():
                r = json.loads(ln)
                done[r[key]] = r
    return done


def flag_bnd_str(flags: int) -> str:
    b = [str(i) for i in range(14) if (flags >> i) & 1]
    return ",".join(b) if b else "-"


def full_post_health(fb: L.FastModeBoard, sr: L.ModeStimRef) -> bool:
    sh = fb.b.run(0, sr.n_slots, 0, 1, L.DRAIN_LAT14)
    rawh, _ = fb.read_out(sh["out_words"])
    tsh = fb.b.tmr_stat()
    evh = sr.eval_static_run(rawh, sh)
    st = fb.b.status().status()
    return (evh["ok"] and tsh["flags"] == 0 and tsh["dis_cycles"] == 0
            and tsh["obs_cycles"] == sr.n_valid and L.obs_clean(st))


def init_session(port: str, udp_iface: str, usr_hex: str, sr: L.ModeStimRef) -> L.FastModeBoard:
    fb = L.FastModeBoard(port, udp_iface, rsr=False)
    ping = fb.b.ping()
    if str(ping["usr_access"]).lower() != usr_hex.lower():
        fb.close()
        raise L.StopCampaign(f"USR_ACCESS mismatch got={ping['usr_access']} exp={usr_hex}")
    fb.ensure_obs_clean()
    fb.configure_net()
    fb.load_stim_verified(sr.words)
    if not full_post_health(fb, sr):
        fb.close()
        raise L.StopCampaign("TMR-D session init full-image health FAIL")
    return fb


def run_phase_a(a) -> int:
    out_dir = Path(a.out)
    out_dir.mkdir(parents=True, exist_ok=True)
    jsonl_p = out_dir / "shots.jsonl"
    bit_p = Path(a.bit)

    sr = L.ModeStimRef(a.mode, "lat14", stim_dir=Path(a.stim_dir) if a.stim_dir else None)
    targets = load_tsv(Path(a.targets))
    if a.limit > 0:
        targets = targets[:a.limit]
    done = load_done(jsonl_p, "shot")
    counts = Counter(r["label"] for r in done.values())
    consec_u = 0
    reprog_cnt = 0
    max_u = 50  # TASK_fix.md §6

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
                    "plane": t.get("plane", "-"), "subclass": t.get("subclass", "-"),
                    "class": t.get("class", "-"), "stage": t.get("stage", "-"),
                    "map_bnd": t.get("map_bnd", "-"),
                    "utc": L.utc_now(), "reprogram": False,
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
                    ts1 = fb.b.tmr_stat()
                    ev1, sp1 = sr.eval_static_run(raw1, s1, return_sparse=True)

                    cur_step = "sem_idle_after_run"
                    fb.assert_sem_idle("sem_idle_after_run")

                    cur_step = "repair"
                    rep = fb.sem_repair_bits([sem_n])

                    cur_step = "post_health"
                    post_ok = full_post_health(fb, sr)

                    rec.update(ev1)
                    rec["flags"] = f"{ts1['flags']:04x}"
                    rec["flags_int"] = ts1["flags"]
                    rec["flag_bnd"] = flag_bnd_str(ts1["flags"])
                    rec["dis_cycles"] = ts1["dis_cycles"]
                    rec["obs_cycles"] = ts1["obs_cycles"]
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
                    elif not ev1["ok"]:
                        rec["label"] = "F"
                        rec["u_step"] = ""
                        rec["u_reason"] = ""
                    elif ts1["flags"] != 0 or ts1["dis_cycles"] > 0:
                        rec["label"] = "T"
                        rec["u_step"] = ""
                        rec["u_reason"] = ""
                    else:
                        rec["label"] = "N"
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
                        raise L.StopCampaign(f"TMR-D A U limit: consec={consec_u} total={counts['U']}")
                else:
                    consec_u = 0

                if len(done) % 200 == 0 or len(done) == len(targets):
                    dt = time.monotonic() - t_campaign
                    rate = n_run / dt if dt > 0 else 0.0
                    print(f"TMRD-A {a.mode} {len(done)}/{len(targets)} "
                          f"N={counts['N']} T={counts['T']} F={counts['F']} U={counts['U']} "
                          f"rate={rate:.2f}/s ({1/rate if rate else 0:.2f}s/shot)", flush=True)
    finally:
        spw.close()
        fb.close()

    print(f"TMRD_PHASE_A {a.mode} DONE total={len(done)} counts={dict(counts)}")
    return 0


def run_phase_b(a) -> int:
    out_dir = Path(a.out)
    out_dir.mkdir(parents=True, exist_ok=True)
    jsonl_p = out_dir / "trials.jsonl"
    bit_p = Path(a.bit)

    sr = L.ModeStimRef(a.mode, "lat14", stim_dir=Path(a.stim_dir) if a.stim_dir else None)
    pairs = load_tsv(Path(a.pairs))
    if a.limit > 0:
        pairs = pairs[:a.limit]
    done = load_done(jsonl_p, "pair")
    counts = Counter(r["outcome"] for r in done.values())
    consec_u = 0
    reprog_cnt = 0
    max_u = 20

    fb = init_session(a.port, a.udp_iface, a.usr, sr)
    spw = L.SparseDiffWriter(out_dir / "sparse_diffs.jsonl.gz")
    t_campaign = time.monotonic()
    n_run = 0
    try:
        with jsonl_p.open("a", encoding="utf-8") as jf:
            for p in pairs:
                pid = p["pair"]
                if pid in done:
                    continue
                s1_n = p["first_sem_n"].upper()
                s2_n = p["second_sem_n"].upper()
                t0 = time.monotonic()
                rec = {
                    "run": int(p["run"]), "pair": pid, "cell": p["cell"],
                    "first_sem_n": s1_n, "second_sem_n": s2_n,
                    "first_label": p["first_label"], "second_label": p["second_label"],
                    "same_bnd": p["same_bnd"],
                    "utc": L.utc_now(), "reprogram": False,
                }
                need_reprog = False
                cur_step = "pre_obs"
                try:
                    fb.ensure_obs_clean(step="pre_obs")
                    cur_step = "inject_1"
                    fb.sem_inject_bit(s1_n, step_prefix="inject_1")
                    cur_step = "sem_idle_before_r1"
                    fb.assert_sem_idle("sem_idle_before_r1")

                    cur_step = "run_1"
                    r1_sum = fb.b.run(0, sr.n_slots, 0, 1, L.DRAIN_LAT14)
                    r1_raw, _ = fb.read_out(r1_sum["out_words"])
                    r1_ts = fb.b.tmr_stat()
                    r1_ev = sr.eval_static_run(r1_raw, r1_sum)
                    fb.assert_sem_idle("sem_idle_after_r1")

                    cur_step = "inject_2"
                    fb.sem_inject_bit(s2_n, step_prefix="inject_2")
                    fb.assert_sem_idle("sem_idle_before_r2")

                    cur_step = "run_2"
                    r2_sum = fb.b.run(0, sr.n_slots, 0, 1, L.DRAIN_LAT14)
                    r2_raw, r2_u = fb.read_out(r2_sum["out_words"])
                    r2_ts = fb.b.tmr_stat()
                    r2_ev, sp2 = sr.eval_static_run(r2_raw, r2_sum, return_sparse=True)
                    fb.assert_sem_idle("sem_idle_after_r2")

                    cur_step = "repair"
                    rep = fb.sem_repair_bits([s1_n, s2_n])

                    cur_step = "post_health"
                    post_ok = full_post_health(fb, sr)

                    rec["r1_ok"] = r1_ev["ok"]
                    rec["r1_flags"] = f"{r1_ts['flags']:04x}"
                    rec["r1_flags_eq_a"] = int(rec["r1_flags"] == p["first_a_flags"].lower())
                    rec["r1_obs_cycles"] = r1_ts["obs_cycles"]
                    rec["r2_ok"] = r2_ev["ok"]
                    rec["r2_diff_golden"] = r2_ev["diff_golden"]
                    rec["r2_diff_stamps"] = r2_ev["diff_stamps"]
                    rec["r2_max_abs_lsb"] = r2_ev["max_abs_lsb"]
                    rec["r2_gt32"] = r2_ev["f_gt32"]
                    rec["r2_flags"] = f"{r2_ts['flags']:04x}"
                    rec["r2_flag_bnd"] = flag_bnd_str(r2_ts["flags"])
                    rec["r2_dis_cycles"] = r2_ts["dis_cycles"]
                    rec["r2_obs_cycles"] = r2_ts["obs_cycles"]
                    rec["udp"] = r2_u
                    rec["repair_clean"] = rep["clean"]
                    rec["repair_o"] = rep["o_txt"]
                    rec["post_ok"] = post_ok
                    if sp2 and sp2["diffs"]:
                        spw.write({"pair": pid, "cell": p["cell"], "r2": sp2})

                    if not rep["clean"] or not post_ok:
                        rec["outcome"] = "U"
                        rec["u_step"] = "repair" if not rep["clean"] else "post_health"
                        rec["u_reason"] = "repair_unclean" if not rep["clean"] else "post_health_fail"
                        need_reprog = True
                    else:
                        rec["outcome"] = "OK" if r2_ev["ok"] else "FAIL"
                        rec["u_step"] = ""
                        rec["u_reason"] = ""
                except L.ReprogramNeeded as exc:
                    rec["outcome"] = "U"
                    rec["u_step"] = exc.step
                    rec["u_reason"] = str(exc)[:200]
                    need_reprog = True
                except (L.BoardError, TimeoutError, OSError) as exc:
                    rec["outcome"] = "U"
                    rec["u_step"] = cur_step
                    rec["u_reason"] = str(exc)[:200]
                    need_reprog = True

                if need_reprog:
                    reprog_cnt += 1
                    rec["reprogram"] = True
                    fb.close()
                    L.reprogram_volatile(bit_p, out_dir / f"reprog_{reprog_cnt}_{pid}.log")
                    fb = init_session(a.port, a.udp_iface, a.usr, sr)

                rec["pair_s"] = round(time.monotonic() - t0, 3)
                jf.write(json.dumps(rec) + "\n")
                jf.flush()
                done[pid] = rec
                counts[rec["outcome"]] += 1
                n_run += 1

                if rec["outcome"] == "U":
                    consec_u += 1
                    if consec_u >= 3 or counts["U"] > max_u:
                        raise L.StopCampaign(f"TMR-D B U limit: consec={consec_u} total={counts['U']}")
                else:
                    consec_u = 0

                if len(done) % 100 == 0 or len(done) == len(pairs):
                    dt = time.monotonic() - t_campaign
                    rate = n_run / dt if dt > 0 else 0.0
                    print(f"TMRD-B {a.mode} {len(done)}/{len(pairs)} "
                          f"OK={counts['OK']} FAIL={counts['FAIL']} U={counts['U']} "
                          f"rate={rate:.2f}/s ({1/rate if rate else 0:.2f}s/pair)", flush=True)
    finally:
        spw.close()
        fb.close()

    print(f"TMRD_PHASE_B {a.mode} DONE total={len(done)} counts={dict(counts)}")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--phase", required=True, choices=("a", "b"))
    ap.add_argument("--mode", required=True)
    ap.add_argument("--usr", required=True)
    ap.add_argument("--targets", default="")
    ap.add_argument("--pairs", default="")
    ap.add_argument("--bit", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--stim-dir", default="")
    ap.add_argument("--port", default="/dev/ttyACM0")
    ap.add_argument("--udp-iface", default="enp4s0")
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    return run_phase_a(a) if a.phase == "a" else run_phase_b(a)


if __name__ == "__main__":
    sys.exit(main())

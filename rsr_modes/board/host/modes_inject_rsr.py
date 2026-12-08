#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""CR-aligned accelerated persistent-session Phase A (5,000 singles) & Phase B (800 pairs) runner for RSR.

Aligned with HV_review.md §3 & §6 and TASK_fix.md §2:
  - HANG rule (CR v4p_v4_scout.py:286): ANY run (A or B) with n_out < n_expected -> hang=True, label=U!
  - Wrong words (CR LEGAL_TABLES=10..13): `wrong` = `wrong_legal` (not matching any REF[10..13]);
    `wrong_nact` also preserved alongside.
  - Post-repair health runs the FULL stimulus image (100% of valid vectors!), checking mask=0, alarm=0, mis=0.
  - After volatile reload, runs BOTH H_en0 (REF[13]) and H_en1 (REF[12]) full health checks!
  - Checks SEM idle + essential/uncorrectable flags before & after every injected run and after I/N.
  - Saves lossless sparse output diffs to <out>/sparse_diffs.jsonl.gz.
  - Records exact `u_step` on every U; supports `--only-ids` for targeted re-runs (e.g. HV 5 targets).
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
import modes_board_lib as L    # noqa: E402
import modes_stats_paper as SP  # noqa: E402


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


def n_act_from_stat(stat: dict) -> int:
    removed = bin(int(stat["mask"])).count("1")
    rov = 1 if stat.get("roving") else 0
    return 13 - removed - rov


def run_ab_pair(fb: L.FastModeBoard, sr: L.ModeStimRef, step_prefix: str = ""):
    """Execute Run A then Run B (no clear between them) with CR SEM-idle & sparse-diff checks.

    Transport errors are re-raised with the exact run tag so ledgers can record
    u_step=run_A/run_B rather than the ambiguous legacy run_AB.
    """
    out, sps = [], []
    for tag in ("A", "B"):
        try:
            fb.assert_sem_idle(f"{step_prefix}sem_idle_before_{tag}")
            sm = fb.b.run(0, sr.n_slots, 0, 1, L.DRAIN_LAT15)
            raw, uinfo = fb.read_out(sm["out_words"])
            st = fb.b.rsr_stat()
            ev = fb.b.rsr_ev(0, min(st["nevents"], 128)) if st["nevents"] else []
            n_act = n_act_from_stat(st)
            ev_eval, sp = sr.eval_rsr_run(raw, sm, n_act=n_act, return_sparse=True)
            ev_eval["stat"] = st
            ev_eval["events"] = [[x["stamp"], x["type"], x["stage"], x["cand"]] for x in ev]
            ev_eval["summary"] = {k: sm[k] for k in ("n_in", "n_out", "ce_count", "underflow", "fifo_ovf", "out_ovf")}
            ev_eval["udp"] = uinfo
            fb.assert_sem_idle(f"{step_prefix}sem_idle_after_{tag}")
        except L.ReprogramNeeded:
            raise
        except (L.BoardError, TimeoutError, OSError) as exc:
            raise L.ReprogramNeeded(f"run {tag} transport error: {exc}", step=f"{step_prefix}run_{tag}") from exc
        out.append(ev_eval)
        sps.append(sp)
    return out[0], out[1], sps[0], sps[1]


def raw_label_of(rA: dict, rB: dict) -> str:
    """CR-aligned raw label: HANG on EITHER Run A or Run B -> U; else Clause (ii) on Run B tail."""
    if rA.get("hang") or rB.get("hang"):
        return "U"
    alarm = bool(rB["stat"]["alarm"])
    bad = (rB["tail_bad"] > 0) or (not rB["crc_ok"]) or (rB["n_out"] != rB["n_expected"]) or (rB["n_act"] not in (10, 11, 12, 13))
    if bad:
        return "F_alarm" if alarm else "F_silent"
    if alarm:
        return "A"
    touched = (
        rB["stat"]["mask"] or rA["events"] or rB["events"]
        or rA["wrong_legal"] or rB["wrong_legal"]
        or rA["diff_ref12"] or rB["diff_ref12"]
        or rA["stat"]["mis"] or rB["stat"]["mis"]
    )
    return "T" if touched else "N"


def flush_and_full_post_health(fb: L.FastModeBoard, sr: L.ModeStimRef, dwell: int = 16) -> tuple[bool, int]:
    """CR-aligned post-repair health: flush + FULL stimulus image at rsr_en=1.

    The health pass applies the complete CR checklist (nevents==0, roving==True,
    mask/mis/alarm clear, all run-summary error counters zero, exact REF[12] stream,
    obs_clean before/after).  See FastModeBoard.rsr_health.
    """
    sf = fb.b.run(0, L.FLUSH_SLOTS, 0, 1, L.DRAIN_LAT15)
    h = fb.rsr_health(sr, n_act=12, en=True, dwell=dwell, check_uart_eq=False)
    return bool(h["ok"]), int(sf["n_out"])


def init_session(port: str, udp_iface: str, usr_hex: str, sr: L.ModeStimRef, dwell: int = 16) -> L.FastModeBoard:
    """Session init / post-reprogram check: runs BOTH H_en0 (REF[13]) and H_en1 (REF[12]) per CR §4.6!"""
    fb = L.FastModeBoard(port, udp_iface, rsr=True)
    ping = fb.b.ping()
    if str(ping["usr_access"]).lower() != usr_hex.lower():
        fb.close()
        raise L.StopCampaign(f"USR_ACCESS mismatch got={ping['usr_access']} exp={usr_hex}")
    fb.ensure_obs_clean()
    fb.configure_net()
    fb.load_stim_verified(sr.words)

    # H_en0: rsr_en=0 -> REF[13]; CR requires UDP byte-for-byte equal to UART here.
    h0 = fb.rsr_health(sr, n_act=13, en=False, dwell=dwell, check_uart_eq=True)
    if not h0["ok"]:
        fb.close()
        raise L.StopCampaign(f"RSR session init H_en0 FAIL: reasons={h0['reasons']} eval={h0['eval']} stat={h0['stat']}")

    # H_en1: rsr_en=1 -> REF[12]
    ok1, _ = flush_and_full_post_health(fb, sr, dwell=dwell)
    if not ok1:
        fb.close()
        raise L.StopCampaign("RSR session init H_en1 FAIL")
    return fb


def run_phase_a(a) -> int:
    out_dir = Path(a.out)
    out_dir.mkdir(parents=True, exist_ok=True)
    jsonl_p = out_dir / "shots.jsonl"
    bit_p = Path(a.bit)

    sr = L.ModeStimRef(a.mode, "lat15",
                       stim_dir=Path(a.stim_dir) if a.stim_dir else None,
                       legacy_bit15=a.legacy_bit15)
    targets = load_tsv(Path(a.targets))
    if a.only_ids:
        want = {x.strip() for x in a.only_ids.split(",") if x.strip()}
        targets = [t for t in targets if t["shot"] in want]
    if a.limit > 0:
        targets = targets[:a.limit]
    done = load_done(jsonl_p, "shot")
    counts = Counter(r.get("final_label", r["label"]) for r in done.values())
    consec_u = 0
    reprog_cnt = 0
    max_u = 50  # TASK_fix.md §6

    fb = init_session(a.port, a.udp_iface, a.usr, sr, dwell=a.dwell)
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
                    "group": t.get("group", "-"), "class": t.get("class", "-"),
                    "iter": t.get("iter", "-"),
                    "utc": L.utc_now(), "reprogram": False,
                }
                need_reprog = False
                cur_step = "pre_obs"
                try:
                    fb.ensure_obs_clean(step="pre_obs")
                    cur_step = "rsr_cfg"
                    fb.b.rsr_cfg(en=True, dwell=a.dwell, clear=True)
                    cur_step = "inject"
                    fb.sem_inject_bit(sem_n, step_prefix="inject")

                    cur_step = "run_AB"
                    rA, rB, spA, spB = run_ab_pair(fb, sr)

                    cur_step = "repair"
                    rep = fb.sem_repair_bits([sem_n])

                    cur_step = "post_health"
                    post_ok, flush_nout = flush_and_full_post_health(fb, sr, dwell=a.dwell)

                    rec["A"] = rA
                    rec["B"] = rB
                    rec["hang"] = bool(rA["hang"] or rB["hang"])
                    rec["bad"] = int(rB["tail_bad"] > 0 or (not rB["crc_ok"]) or rB["n_out"] != rB["n_expected"])
                    rec["removed"] = bin(int(rB["stat"]["mask"])).count("1")
                    rec["alarm_why"] = L.alarm_why_str(rA, rB)
                    rec["repair_clean"] = rep["clean"]
                    rec["repair_o"] = rep["o_txt"]
                    rec["flush_n_out"] = flush_nout
                    rec["post_health"] = post_ok
                    if (spA and spA["diffs"]) or (spB and spB["diffs"]):
                        spw.write({"shot": shot, "sem_n": sem_n, "A": spA, "B": spB})

                    if not rep["clean"] or not post_ok:
                        rec["label"] = "U"
                        rec["final_label"] = "U"
                        rec["clause_i"] = "U"
                        rec["u_step"] = "repair" if not rep["clean"] else "post_health"
                        rec["u_reason"] = "repair_unclean" if not rep["clean"] else "post_health_fail"
                        need_reprog = True
                    elif rec["hang"]:
                        rec["label"] = "U"
                        rec["final_label"] = "U"
                        rec["clause_i"] = "U"
                        # Keep the target's mapping class.  Legacy ledgers overwrote it with
                        # HANG; new records store the verdict side only in `hang` (FIX_review §4.6).
                        rec["hang"] = True
                        hang_steps = [nm for nm, rr in (("run_A", rA), ("run_B", rB)) if rr.get("hang")]
                        rec["u_step"] = "+".join(hang_steps) if hang_steps else "run_AB"
                        rec["u_reason"] = f"hang n_out_A={rA['n_out']} n_out_B={rB['n_out']}"
                    else:
                        rec["label"] = raw_label_of(rA, rB)
                        fl, ci, margin = SP.rsr_final_label(rec)
                        rec["final_label"] = fl
                        rec["clause_i"] = ci
                        rec["clause_i_margin"] = margin
                        rec["u_step"] = ""
                        rec["u_reason"] = ""
                except L.ReprogramNeeded as exc:
                    rec["label"] = "U"
                    rec["final_label"] = "U"
                    rec["clause_i"] = "U"
                    rec["hang"] = False
                    rec["u_step"] = exc.step
                    rec["u_reason"] = str(exc)[:200]
                    need_reprog = True
                except (L.BoardError, TimeoutError, OSError) as exc:
                    rec["label"] = "U"
                    rec["final_label"] = "U"
                    rec["clause_i"] = "U"
                    rec["hang"] = True
                    rec["u_step"] = cur_step
                    rec["u_reason"] = str(exc)[:200]
                    need_reprog = True

                if need_reprog:
                    reprog_cnt += 1
                    rec["reprogram"] = True
                    fb.close()
                    L.reprogram_volatile(bit_p, out_dir / f"reprog_{reprog_cnt}_{shot}.log")
                    fb = init_session(a.port, a.udp_iface, a.usr, sr, dwell=a.dwell)

                rec["elapsed_s"] = round(time.monotonic() - t0, 3)
                jf.write(json.dumps(rec) + "\n")
                jf.flush()
                done[shot] = rec
                counts[rec["final_label"]] += 1
                n_run += 1

                if rec["final_label"] == "U":
                    consec_u += 1
                    if consec_u >= 3 or counts["U"] > max_u:
                        raise L.StopCampaign(f"RSR A U limit: consec={consec_u} total={counts['U']}")
                else:
                    consec_u = 0

                if len(done) % 200 == 0 or len(done) == len(targets):
                    dt = time.monotonic() - t_campaign
                    rate = n_run / dt if dt > 0 else 0.0
                    print(f"RSR-A {a.mode} {len(done)}/{len(targets)} "
                          f"N={counts['N']} T={counts['T']} A={counts['A']} "
                          f"Fal={counts['F_alarm']} Fsi={counts['F_silent']} U={counts['U']} "
                          f"rate={rate:.2f}/s ({1/rate if rate else 0:.2f}s/shot)", flush=True)
    finally:
        spw.close()
        fb.close()

    print(f"RSR_PHASE_A {a.mode} DONE total={len(done)} counts={dict(counts)}")
    return 0


def run_phase_b(a) -> int:
    out_dir = Path(a.out)
    out_dir.mkdir(parents=True, exist_ok=True)
    jsonl_p = out_dir / "trials.jsonl"
    bit_p = Path(a.bit)

    sr = L.ModeStimRef(a.mode, "lat15",
                       stim_dir=Path(a.stim_dir) if a.stim_dir else None,
                       legacy_bit15=a.legacy_bit15)
    pairs = load_tsv(Path(a.pairs))
    if a.only_ids:
        want = {x.strip() for x in a.only_ids.split(",") if x.strip()}
        pairs = [p for p in pairs if p["pair"] in want]
    if a.limit > 0:
        pairs = pairs[:a.limit]
    done = load_done(jsonl_p, "trial")
    counts = Counter(r["outcome"] for r in done.values())
    consec_u = 0
    reprog_cnt = 0
    max_u = 20

    fb = init_session(a.port, a.udp_iface, a.usr, sr, dwell=a.dwell)
    spw = L.SparseDiffWriter(out_dir / "sparse_diffs.jsonl.gz")
    t_campaign = time.monotonic()
    n_run = 0
    try:
        with jsonl_p.open("a", encoding="utf-8") as jf:
            for p in pairs:
                tid = p["pair"]
                if tid in done:
                    continue
                s1_n = p["first_sem_n"].upper()
                s2_n = p["second_sem_n"].upper()
                t0 = time.monotonic()
                rec = {
                    "run": int(p["run"]), "trial": tid, "cell": p["cell"],
                    "first_sem_n": s1_n, "second_sem_n": s2_n,
                    "first_label": p["first_label"], "second_label": p["second_label"],
                    "utc": L.utc_now(), "reprogram": False,
                }
                need_reprog = False
                cur_step = "pre_obs"
                try:
                    fb.ensure_obs_clean(step="pre_obs")
                    cur_step = "rsr_cfg"
                    fb.b.rsr_cfg(en=True, dwell=a.dwell, clear=True)

                    cur_step = "inject_1"
                    fb.sem_inject_bit(s1_n, step_prefix="inject_1")
                    cur_step = "step0_AB"
                    s0A, s0B, sp0A, sp0B = run_ab_pair(fb, sr, step_prefix="s0_")
                    st0 = {"sem_n": s1_n, "A": s0A, "B": s0B, "hang": bool(s0A["hang"] or s0B["hang"]),
                           "label": raw_label_of(s0A, s0B)}
                    fl0, ci0, m0 = SP.rsr_final_label(st0)
                    st0["final_label"], st0["clause_i"], st0["clause_i_margin"] = fl0, ci0, m0

                    cur_step = "inject_2"
                    fb.sem_inject_bit(s2_n, step_prefix="inject_2")
                    cur_step = "step1_AB"
                    s1A, s1B, sp1A, sp1B = run_ab_pair(fb, sr, step_prefix="s1_")
                    st1 = {"sem_n": s2_n, "A": s1A, "B": s1B, "hang": bool(s1A["hang"] or s1B["hang"]),
                           "label": raw_label_of(s1A, s1B)}
                    fl1, ci1, m1 = SP.rsr_final_label(st1)
                    st1["final_label"], st1["clause_i"], st1["clause_i_margin"] = fl1, ci1, m1

                    cur_step = "repair"
                    rep = fb.sem_repair_bits([s1_n, s2_n])

                    cur_step = "post_health"
                    post_ok, flush_nout = flush_and_full_post_health(fb, sr, dwell=a.dwell)

                    rec["steps"] = [st0, st1]
                    rec["repair_clean"] = rep["clean"]
                    rec["repair_o"] = rep["o_txt"]
                    rec["flush_n_out"] = flush_nout
                    rec["post_health"] = post_ok
                    if any(sp and sp["diffs"] for sp in (sp0A, sp0B, sp1A, sp1B)):
                        spw.write({"trial": tid, "cell": p["cell"],
                                   "s0A": sp0A, "s0B": sp0B, "s1A": sp1A, "s1B": sp1B})

                    if not rep["clean"] or not post_ok:
                        rec["outcome"] = "U"
                        rec["u_step"] = "repair" if not rep["clean"] else "post_health"
                        rec["u_reason"] = "repair_unclean" if not rep["clean"] else "post_health_fail"
                        need_reprog = True
                    elif st1["hang"]:
                        rec["outcome"] = "U"
                        rec["u_step"] = "step1_A" if s1A["hang"] else "step1_B"
                        rec["u_reason"] = f"hang s1A={s1A['n_out']} s1B={s1B['n_out']}"
                    else:
                        rec["outcome"] = fl1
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
                    L.reprogram_volatile(bit_p, out_dir / f"reprog_{reprog_cnt}_{tid}.log")
                    fb = init_session(a.port, a.udp_iface, a.usr, sr, dwell=a.dwell)

                rec["elapsed_s"] = round(time.monotonic() - t0, 3)
                jf.write(json.dumps(rec) + "\n")
                jf.flush()
                done[tid] = rec
                counts[rec["outcome"]] += 1
                n_run += 1

                if rec["outcome"] == "U":
                    consec_u += 1
                    if consec_u >= 3 or counts["U"] > max_u:
                        raise L.StopCampaign(f"RSR B U limit: consec={consec_u} total={counts['U']}")
                else:
                    consec_u = 0

                if len(done) % 100 == 0 or len(done) == len(pairs):
                    dt = time.monotonic() - t_campaign
                    rate = n_run / dt if dt > 0 else 0.0
                    print(f"RSR-B {a.mode} {len(done)}/{len(pairs)} "
                          f"counts={dict(counts)} rate={rate:.2f}/s ({1/rate if rate else 0:.2f}s/pair)", flush=True)
    finally:
        spw.close()
        fb.close()

    print(f"RSR_PHASE_B {a.mode} DONE total={len(done)} counts={dict(counts)}")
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
    ap.add_argument("--legacy-bit15", action="store_true")
    ap.add_argument("--only-ids", default="")
    ap.add_argument("--port", default="/dev/ttyACM0")
    ap.add_argument("--udp-iface", default="enp4s0")
    ap.add_argument("--dwell", type=int, default=16)
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    return run_phase_a(a) if a.phase == "a" else run_phase_b(a)


if __name__ == "__main__":
    sys.exit(main())

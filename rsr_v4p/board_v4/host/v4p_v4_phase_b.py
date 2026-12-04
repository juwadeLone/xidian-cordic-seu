#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Double-fault (Phase B) sequential SEM injection runner for RSR-v4P v4 (USR_ACCESS c5e94004).

Matches RSR-v4P v2 / RSR v3.2 host/inject_v32.py --part C protocol:
  - Per trial (ordered pair step 1 -> step 2, NO clear/repair between steps):
      1. RSR_CFG clear, rsr_en=1, dwell=16
      2. Step 1: SEM I -> N <sem_n_1>; Run A1 + Run B1 (UDP read-back); classify Step 1
      3. Step 2: SEM I -> N <sem_n_2> (fault 1 & mask/roving/alarm remain active!);
                 Run A2 + Run B2 (UDP read-back); classify Step 2 against REF[n]
      4. Repair: SEM I -> N <sem_n_2>, SEM I -> N <sem_n_1> (reverse order);
                 SEM S -> O clean report check; flush (64 slots); post-health (4,096 slots)
  - Automatic volatile JTAG reprogram recovery on HANG / REPAIR_UNCONFIRMED (U).
  - Fully resumable via <out>/trials.jsonl.
"""
from __future__ import annotations

import argparse
import csv
import json
import sys
import time
from collections import Counter
from pathlib import Path

HOST_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(HOST_DIR))
import v4p_v4_scout as SC  # noqa: E402

REF_ALL = {m: SC.M.ref(m) for m in range(0, 14)}
LEGAL_N = (10, 11, 12, 13)

TRIAL_COLS = [
    "trial", "cell", "first_s_shot", "second_s_shot", "first_sem_n", "second_sem_n",
    "first_s_label", "second_s_label", "first_label", "first_class", "first_mask_B",
    "label", "class", "class_ref", "unconfirmed_why",
    "removed", "n_removed", "bad", "n", "bad32", "maxerr", "hang",
    "wrong_A2", "wrong_B2", "alarm_why", "mask_B", "roving_B", "alarm_B",
    "mis_A1", "mis_B1", "mis_A2", "mis_B2",
    "post_health", "reprogram", "elapsed_s",
]


def classify_v4p4_step(rA, rB, outs_b, codes, fault_stages):
    st = rB["stat"]
    tail = [(c, v) for c, (_t, v) in zip(codes[-SC.TAIL:], outs_b[-SC.TAIL:])]
    mask = st["mask"]
    roving = bool(st["roving"])
    alarm = bool(st["alarm"])
    rem = [j for j in range(13) if (mask >> j) & 1]
    n = (12 - len(rem)) if roving else (13 - len(rem))
    if n not in LEGAL_N:
        bad = sum(1 for c, v in tail if v != REF_ALL[12][c])
        b32, mx = SC.G6.err_stats(tail, REF_ALL, 12)
        return {
            "class": "WRONG", "removed": rem, "bad": max(bad, 1), "n": n,
            "bad32": b32, "maxerr": mx, "label": "F_alarm" if alarm else "F_silent",
        }
    cls, rem, bad, n = SC.G6.classify_shot(mask, roving, alarm, tail, fault_stages, REF_ALL)
    b32, mx = SC.G6.err_stats(tail, REF_ALL, n)
    rec_part = {"class": cls, "removed": rem, "bad": bad, "n": n, "bad32": b32, "maxerr": mx}
    rec_part["label"] = SC.label_of({"class": cls, "bad": bad, "A": rA, "B": rB})
    return rec_part


class PhaseBRunner(SC.ScoutRunner):
    def do_trial(self, tr, rec):
        t0 = time.monotonic()
        self.b.rsr_cfg(1, self.dwell, clear=True)
        rec["stat_before"] = self.b.rsr_stat()
        steps, injected, stages = [], [], set()
        rec["steps"] = steps
        rec["injected"] = injected

        for tg in tr["steps"]:
            srec = {
                "step": tg["step"], "from_shot": tg["from_shot"], "sem_n": tg["sem_n"],
                "iter": tg["iter"], "group": tg["group"], "s_label": tg["s_label"],
                "fault_stages": tg["fault_stages"],
            }
            steps.append(srec)
            self.inject(tg["sem_n"], srec, "inject")
            injected.append(tg["sem_n"])
            stages |= set(tg["fault_stages"])
            srec["fault_stages_union"] = sorted(stages)
            name = f"{tr['trial']}_s{tg['step']}"
            hang = False
            outs_b = []
            for tag in ("A", "B"):
                r, outs = self.run(tag, name, srec, save_raw=False)
                if not r["sem_idle"]:
                    raise SC.Stop(f"{name} run {tag}: SEM not idle during run")
                hang = hang or r["hang"]
                self.extras(r, outs)
                if tag == "B":
                    outs_b = outs
            srec["hang"] = hang
            rA, rB = srec["A"], srec["B"]
            srec["wrong_A"], srec["wrong_B"] = rA["wrong"], rB["wrong"]
            srec["alarm_why"] = SC.alarm_why_v4p(rA, rB)
            if hang:
                srec["class"] = "HANG"
                srec["label"] = "U"
                rec["hang"] = True
                rec["steps_not_injected"] = [x["step"] for x in tr["steps"] if x["step"] > tg["step"]]
                break
            cinfo = classify_v4p4_step(rA, rB, outs_b, self.codes, sorted(stages))
            srec.update(cinfo)

        last = steps[-1]
        for k in ("class", "removed", "bad", "n", "bad32", "maxerr", "alarm_why", "label"):
            if k in last:
                rec[k] = last[k]
        rec["first_label"] = steps[0].get("label", "-")
        rec["first_class"] = steps[0].get("class", "-")
        rec["hang"] = bool(rec.get("hang", False))

        rec["repair_steps"] = []
        for sem_n in reversed(injected):
            holder = {}
            try:
                self.inject(sem_n, holder, "repair")
            finally:
                rec["repair_steps"].append(holder.get("repair"))
        rec["repair"] = {"flipbacks": rec["repair_steps"]}
        self.confirm_repair(rec)
        rec["elapsed_s"] = round(time.monotonic() - t0, 2)


def trial_row(tr, r):
    s1 = r.get("steps", [{}])[0] if r.get("steps") else {}
    s2 = r.get("steps", [{}])[-1] if r.get("steps") else {}
    st1B = s1.get("B", {}).get("stat", {})
    st2B = s2.get("B", {}).get("stat", {})
    rem = r.get("removed", [])
    return {
        "trial": tr["trial"], "cell": tr["cell"],
        "first_s_shot": tr["steps"][0]["from_shot"], "second_s_shot": tr["steps"][1]["from_shot"],
        "first_sem_n": tr["steps"][0]["sem_n"], "second_sem_n": tr["steps"][1]["sem_n"],
        "first_s_label": tr["steps"][0]["s_label"], "second_s_label": tr["steps"][1]["s_label"],
        "first_label": r.get("first_label", "-"), "first_class": r.get("first_class", "-"),
        "first_mask_B": f"{st1B['mask']:04x}" if "mask" in st1B else "-",
        "label": "U" if r.get("class") in ("HANG", "REPAIR_UNCONFIRMED") else r.get("label", "-"),
        "class": r.get("class", "-"), "class_ref": r.get("class_ref", "-"),
        "unconfirmed_why": r.get("unconfirmed_why", "-"),
        "removed": "+".join(str(j) for j in rem) or "-", "n_removed": len(rem),
        "bad": r.get("bad", "-"), "n": r.get("n", "-"), "bad32": r.get("bad32", "-"),
        "maxerr": r.get("maxerr", "-"), "hang": int(bool(r.get("hang"))),
        "wrong_A2": s2.get("wrong_A", "-"), "wrong_B2": s2.get("wrong_B", "-"),
        "alarm_why": r.get("alarm_why", "-"),
        "mask_B": f"{st2B['mask']:04x}" if "mask" in st2B else "-",
        "roving_B": int(st2B["roving"]) if "roving" in st2B else "-",
        "alarm_B": int(st2B["alarm"]) if "alarm" in st2B else "-",
        "mis_A1": s1.get("A", {}).get("stat", {}).get("mis", "-"),
        "mis_B1": st1B.get("mis", "-"),
        "mis_A2": s2.get("A", {}).get("stat", {}).get("mis", "-"),
        "mis_B2": st2B.get("mis", "-"),
        "post_health": int(bool(r.get("post_health"))), "reprogram": int(bool(r.get("reprogram"))),
        "elapsed_s": r.get("elapsed_s", "-"),
    }


def write_summary(out: Path, trials, recs: dict):
    rows = [trial_row(tr, recs[tr["trial"]]) for tr in trials if tr["trial"] in recs]
    with open(out / "v4p4b_trials.tsv", "w", encoding="utf-8", newline="\n") as f:
        f.write("\t".join(TRIAL_COLS) + "\n")
        for row in rows:
            f.write("\t".join(str(row[c]) for c in TRIAL_COLS) + "\n")
    lbl = Counter(r["label"] for r in rows)
    by_cell = {}
    for r in rows:
        by_cell.setdefault(r["cell"], Counter())[r["label"]] += 1
    n_done = len(rows)
    n_u = lbl["U"]
    n_conf = n_done - n_u
    n_f = lbl["F_silent"] + lbl["F_alarm"]
    dual_iso = sum(1 for r in rows if r["label"] == "T" and r["n_removed"] >= 2)
    summary = {
        "n_done": n_done, "n_confirmed": n_conf, "n_unconfirmed": n_u,
        "labels": dict(sorted(lbl.items())),
        "F_total": n_f, "dual_stage_T": dual_iso,
        "by_cell": {c: dict(sorted(cnt.items())) for c, cnt in sorted(by_cell.items())},
    }
    (out / "v4p4b_summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    return summary


def load_trials(steps_tsv: Path):
    by_tr = {}
    order = []
    with open(steps_tsv, encoding="utf-8") as f:
        for r in csv.DictReader(f, delimiter="\t"):
            tid = r["trial"]
            if tid not in by_tr:
                by_tr[tid] = {"trial": tid, "cell": r["cell"], "steps": []}
                order.append(tid)
            by_tr[tid]["steps"].append({
                "step": int(r["step"]), "from_shot": r["from_shot"], "sem_n": r["sem_n"].upper(),
                "iter": r["iter"], "group": r["group"], "s_label": r["s_label"],
                "fault_stages": SC.stages_of(r["iter"]),
            })
    trials = []
    for tid in order:
        tr = by_tr[tid]
        tr["steps"].sort(key=lambda x: x["step"])
        assert len(tr["steps"]) == 2
        trials.append(tr)
    return trials


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", required=True)
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--udp", default="enp4s0")
    ap.add_argument("--expect-usr", required=True)
    ap.add_argument("--expect-dna", default="")
    ap.add_argument("--steps", required=True)
    ap.add_argument("--bit", required=True)
    ap.add_argument("--prog-tcl", required=True)
    ap.add_argument("--vivado", default="/home/xdu/vivado18_3/Vivado/2018.3/bin/vivado")
    ap.add_argument("--out", required=True)
    ap.add_argument("--dwell", type=int, default=16)
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()

    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    jsonl = out / "trials.jsonl"

    trials = load_trials(Path(a.steps))
    if a.limit > 0:
        trials = trials[:a.limit]

    recs = {}
    if jsonl.exists():
        for ln in jsonl.read_text(encoding="utf-8").splitlines():
            if ln.strip():
                obj = json.loads(ln)
                if obj.get("kind") == "trial" and obj.get("complete"):
                    recs[obj["trial"]] = obj

    todo = [t for t in trials if t["trial"] not in recs]
    print(f"V4P4B {len(trials)} trials, {len(recs)} done, {len(todo)} to do; dwell={a.dwell} udp={a.udp}", flush=True)
    if not todo:
        s = write_summary(out, trials, recs)
        print("V4P4B ALL DONE", json.dumps(s["labels"]), flush=True)
        return 0

    def append_rec(obj):
        with open(jsonl, "a", encoding="utf-8") as f:
            f.write(json.dumps(obj, default=str) + "\n")

    def open_board_and_load():
        b = SC.R32.RsrBoardV31(a.port, a.baud)
        p = b.check_ping()
        if p.get("usr_access") != a.expect_usr.lower():
            b.close()
            raise SC.Stop(f"USR_ACCESS {p.get('usr_access')} != {a.expect_usr}")
        if a.expect_dna and p.get("dna") != a.expect_dna.lower():
            b.close()
            raise SC.Stop(f"DNA {p.get('dna')} != {a.expect_dna}")
        rn = PhaseBRunner(b, REF_ALL, out, a.dwell, udp_iface=a.udp)
        b.load_stim(rn.words)
        crc = b.crc_stim(0, len(rn.words))
        if crc != SC.P.crc_words16(rn.words):
            b.close()
            raise SC.Stop(f"stim CRC mismatch {crc:08x}")
        return b, rn

    b, rn = open_board_and_load()
    start_k = 0
    reprog_cnt = 0
    consec_u = 0
    total_u = sum(1 for r in recs.values() if r.get("label") == "U" or r.get("class") in ("HANG", "REPAIR_UNCONFIRMED"))

    try:
        srec = {"kind": "start_health", "ts": SC.now()}
        if not rn.start_health(srec, start_k):
            append_rec(srec)
            raise SC.Stop("initial start health failed")
        append_rec(srec)
        print(f"V4P4B start health ok (UDP==UART: {srec['H_en0'].get('udp_equal')})", flush=True)

        for idx, tr in enumerate(trials, 1):
            if tr["trial"] in recs:
                continue
            rec = {"kind": "trial", "trial": tr["trial"], "cell": tr["cell"], "ts": SC.now(),
                   "shot": tr["trial"], "reprogram": False, "complete": False}
            need_reprog = False
            try:
                rn.do_trial(tr, rec)
                rec["complete"] = True
                consec_u = 0
            except SC.Unconfirmed as e:
                rec["class_ref"] = rec.get("class", "-")
                rec["class"] = "REPAIR_UNCONFIRMED"
                rec["unconfirmed_why"] = str(e)
                rec["label"] = "U"
                rec["reprogram"] = True
                rec["complete"] = True
                need_reprog = True
                consec_u += 1
                total_u += 1
            except SC.Reprogram as e:
                rec["class"] = "HANG"
                rec["hang"] = True
                rec["unconfirmed_why"] = str(e)
                rec["label"] = "U"
                rec["reprogram"] = True
                rec["complete"] = True
                need_reprog = True
                consec_u += 1
                total_u += 1

            recs[tr["trial"]] = rec
            append_rec(rec)
            s2 = rec.get("steps", [{}])[-1] if rec.get("steps") else {}
            st2 = s2.get("B", {}).get("stat", {})
            print(f"V4P4B TRIAL {idx}/{len(trials)} {tr['trial']} {tr['cell']:<7s} "
                  f"s1={rec.get('first_label', '-')}(exp {tr['steps'][0]['s_label']}) "
                  f"s2={rec.get('class', '-')}/{rec.get('label', '-')} "
                  f"mask={st2.get('mask', 0):04x} rov={int(st2.get('roving', 0))} "
                  f"alm={int(st2.get('alarm', 0))} why={rec.get('alarm_why', '-')} "
                  f"bad={rec.get('bad', '-')} max={rec.get('maxerr', '-')} "
                  f"{rec.get('elapsed_s', '-')}s", flush=True)

            if idx % 20 == 0 or need_reprog:
                write_summary(out, trials, recs)

            if need_reprog:
                done_n = len(recs)
                u_limit = max(5, int(0.02 * done_n))
                if consec_u >= 3 or total_u >= u_limit or reprog_cnt >= 20:
                    raise SC.Stop(f"unconfirmed stop: consec_u={consec_u} total_u={total_u} limit={u_limit}")
                reprog_cnt += 1
                print(f"V4P4B REPROGRAM #{reprog_cnt} after {tr['trial']} ({rec['class']}: {rec.get('unconfirmed_why', '')})", flush=True)
                b.close()
                SC.reprogram_board(a.vivado, Path(a.prog_tcl), Path(a.bit), out / f"reprog_{reprog_cnt}.log")
                b, rn = open_board_and_load()
                start_k += 1
                srec = {"kind": "start_health", "ts": SC.now(), "after_reprog": reprog_cnt}
                if not rn.start_health(srec, start_k):
                    append_rec(srec)
                    raise SC.Stop(f"post-reprogram #{reprog_cnt} health failed")
                append_rec(srec)
                print(f"V4P4B post-reprogram #{reprog_cnt} health ok", flush=True)

    except SC.Stop as e:
        print(f"V4P4B STOP: {e}", flush=True)
        write_summary(out, trials, recs)
        return 1
    finally:
        try:
            b.close()
        except Exception:
            pass

    s = write_summary(out, trials, recs)
    print(f"V4P4B DONE n={s['n_done']} confirmed={s['n_confirmed']} F={s['F_total']} dual_T={s['dual_stage_T']} labels={s['labels']}", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())

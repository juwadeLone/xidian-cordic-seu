#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Single-fault SEM injection campaign for RSR-v4P v4 (USR_ACCESS c5e94004).

Exact apples-to-apples protocol with RSR-v4P v2 / RSR v3.2 S1 (host/inject_v32.py):
  - DWELL = 16 (256 samples per off-duty position)
  - Start health: H_en0 (REF[13], both UART & UDP verified byte-equal) + H_en1 (REF[12])
  - Per shot:
      1. RSR_CFG clear, rsr_en=1, dwell=16; SEM I -> N <sem_n> (confirmed SC 10..SC 00..I>)
      2. Run A: whole stimulus image (30,186 slots, 29,016 valid), UDP read-back, RSR_STAT, RSR_EV
      3. Run B: whole stimulus image again (no clear, no repair), UDP read-back, RSR_STAT, RSR_EV
      4. Repair: SEM I -> N <sem_n> flip-back; SEM S -> O (wait <=6s, only SC 02 / O>); status check
      5. Flush (64 slots) -> RSR_CFG clear -> Post-health (4,096 slots, REF[12], clean)
  - Outcome on Run B final RSR_STAT and last TAIL=8192 outputs of Run B:
      N, T, A, F_alarm, F_silent, U (same rules as v4P-v2, v32s & TMR-D Phase A)
  - If HANG or REPAIR_UNCONFIRMED (U): automatically volatile-reprograms via program_k7_volatile.tcl,
    checks board health, and continues (stopping if 3 U in a row or total U >= max(5, 2%)).
  - Resumable via <out>/shots.jsonl.
"""
from __future__ import annotations

import argparse
import csv
import gzip
import hashlib
import importlib.util
import json
import re
import subprocess
import sys
import time
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path

V4P_ROOT = Path(__file__).resolve().parents[2]
V32S_SRC = Path("/home/xdu/l/cordic_seu_work/20261123-lab-rsr-v32s/src")
sys.path.insert(0, str(V4P_ROOT / "model"))
sys.path.insert(0, str(V32S_SRC / "host"))

import rsr4p_v2_ref as M                   # noqa: E402
from cseu import proto as P                # noqa: E402
from cseu import stim as S                 # noqa: E402
from cseu.board import BoardError          # noqa: E402
import cseu_rsr_v32 as R32                 # noqa: E402

_spec = importlib.util.spec_from_file_location("g6_targets_v31", V32S_SRC / "analysis" / "rsr_v31" / "g6_targets.py")
G6 = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(G6)

DRAIN = S.LATENCY + 8
NSLOTS_H = 4096
FLUSH_SLOTS = 64
TAIL = 8192
LEGAL_TABLES = (10, 11, 12, 13)
ALARM_WHY_STAGE = {1: "span", 2: "rmax", 3: "ndec"}
T_I, T_N, T_S, T_O = 3000, 3000, 3000, 8000
REPORT_WAIT_S = 6.0
REPORT_SETTLE_S = 0.5
T_INJ_S = 3.0
POLL_S = 0.005
REPORT_OK_TOKENS = {"O", "SC 02", "O>"}
_LA_RE = re.compile(r"LA\s*([0-9A-Fa-f]{8,10})")
_BT_RE = re.compile(r"BT\s*([0-9A-Fa-f]{2,4})")

CLASS_COLS = [
    "shot", "sem_n", "group", "iter", "class", "class_ref", "unconfirmed_why",
    "removed", "bad", "n", "bad32", "maxerr", "hang", "diff12_A", "wrong_A", "wrong_B",
    "new_events_B", "ev_types_A", "ev_types_B", "alarm_why", "mask_B", "roving_B", "alarm_B",
    "flush_n_out", "post_health", "reprogram", "label",
    "first_wrong_A", "last_wrong_A", "first_wrong_B", "last_wrong_B",
    "gt32_A", "gt32_B", "mis_A", "mis_B", "notready_A", "elapsed_s",
]


class Stop(Exception):
    pass


class Reprogram(Exception):
    pass


class Unconfirmed(Exception):
    pass


def now():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def sha(b: bytes) -> str:
    return hashlib.sha256(b).hexdigest()


def flags(st):
    return [k for k in ("essential", "uncorrectable") if st.get(k)]


def obs_clean(st):
    return bool(st.get("observation")) and not st.get("sem_idle") and not flags(st)


def state_text(st):
    return "+".join(k for k in ("observation", "sem_idle", "essential", "uncorrectable", "injection") if st.get(k)) or "none"


def stages_of(it: str):
    return sorted(int(x) for x in it.split("+")) if it not in ("", "-") else []


def parse_sem_report(t: str) -> dict:
    las = _LA_RE.findall(t)
    return {"la": las[-1].upper() if las else None, "cor": "COR" in t.upper()}


def alarm_why_v4p(*runs):
    if not any(r.get("stat", {}).get("alarm") for r in runs):
        return "-"
    whys = []
    for r in runs:
        for _stp, et, stg, _cand in r.get("events", []):
            if et in (4, 5, 6) and stg in ALARM_WHY_STAGE and ALARM_WHY_STAGE[stg] not in whys:
                whys.append(ALARM_WHY_STAGE[stg])
    return "+".join(whys) or "-"


def label_of(rec):
    if rec.get("hang") or rec.get("class") in ("HANG", "REPAIR_UNCONFIRMED"):
        return "U"
    rA, rB = rec["A"], rec["B"]
    alarm = bool(rB["stat"]["alarm"])
    if rec["bad"]:
        return "F_alarm" if alarm else "F_silent"
    if alarm:
        return "A"
    touched = (
        rB["stat"]["mask"] or rA["events"] or rB["events"]
        or rA["wrong"] or rB["wrong"]
        or rA["diff_ref12"] or rB["diff_ref12"]
        or rA["stat"]["mis"] or rB["stat"]["mis"]
    )
    return "T" if touched else "N"


def reprogram_board(vivado_bin: str, prog_tcl: Path, bit_path: Path, log_path: Path):
    cmd = [vivado_bin, "-mode", "batch", "-nojournal", "-log", str(log_path),
           "-source", str(prog_tcl), "-tclargs", str(bit_path)]
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
    if res.returncode != 0 or "K7_VOLATILE_PROGRAMMED" not in res.stdout:
        raise Stop(f"reprogram failed rc={res.returncode}: {res.stdout[-300:]} {res.stderr[-300:]}")
    time.sleep(1.5)


class ScoutRunner:
    def __init__(self, b, ref, out: Path, dwell: int, udp_iface: str = ""):
        self.b = b
        self.ref = ref
        self.out = out
        self.dwell = dwell
        self.udp_addrs = None
        if udp_iface:
            from cseu import udp as U
            self.udp_addrs = U.iface_addrs(udp_iface)
        words, _ = S.layout()
        self.words = words
        self.codes = [w & 0xFFF for w in words if (w >> 12) & 1]
        self.n_valid = len(self.codes)
        self.n_valid_h = sum(1 for w in words[:NSLOTS_H] if (w >> 12) & 1)
        self.udp_tag = 0

    def read(self, n, r, both=False):
        if not self.udp_addrs or not n:
            return self.b.read_out_raw(0, n) if n else b""
        from cseu import udp as U
        self.udp_tag = (self.udp_tag % 60000) + 1
        raw, st = U.udp_read_out(self.b, 0, n, self.udp_tag, self.udp_addrs[0], self.udp_addrs[1])
        r["udp"] = {k: st.get(k) for k in ("resends", "rdout_fallback_words", "primary_missing_words")}
        if both:
            r["udp_equal"] = (raw == self.b.read_out_raw(0, n))
        return raw

    def sem(self, cmd, ms):
        rep = self.b.sem(cmd, ms)
        return rep.payload.decode("ascii", "replace"), rep.status()

    def wait_injection_done(self, n_text, limit_s):
        text = n_text
        t_end = time.monotonic() + limit_s
        while True:
            rep = self.b.sem_read()
            text += rep.payload.decode("ascii", "replace")
            st = rep.status()
            k = text.find("SC 10")
            after = text[k:] if k >= 0 else ""
            j = after.find("SC 00")
            if j >= 0 and "I>" in after[j:] and st["sem_idle"] and not st["injection"]:
                return True, text[len(n_text):], st
            if time.monotonic() >= t_end:
                return False, text[len(n_text):], st
            time.sleep(POLL_S)

    def drain_report(self, initial, until_s):
        text = initial
        t_end = time.monotonic() + until_s
        settle_end = None
        while True:
            m = list(_LA_RE.finditer(text))
            if m:
                tail = text[m[-1].end():]
                if "O>" in tail:
                    break
                if settle_end is None and ("COR" in tail.upper() or _BT_RE.search(tail)):
                    settle_end = time.monotonic() + REPORT_SETTLE_S
            t_now = time.monotonic()
            if t_now >= t_end or (settle_end is not None and t_now >= settle_end):
                break
            time.sleep(0.05)
            text += self.b.sem_read().payload.decode("ascii", "replace")
        return text[len(initial):]

    def inject(self, sem_n, rec, key):
        fail = Stop if key == "inject" else Unconfirmed
        r = rec[key] = {"sem_n": sem_n, "ts": now()}
        r["sem_I"], st = self.sem("I", T_I)
        r["status_I"] = st
        if flags(st):
            raise fail(f"{key}: {'+'.join(flags(st))} after I, before N")
        try:
            r["sem_N"], r["status_N"] = self.sem("N " + sem_n, T_N)
        except BoardError as e:
            r["sem_N_error"] = str(e)
            raise fail(f"{key}: SEM N not acknowledged: {e}")
        r["done"], r["sem_N_done"], r["status_done"] = self.wait_injection_done(r["sem_N"], T_INJ_S)
        if not r["done"]:
            raise fail(f"{key}: injection not confirmed done")
        if flags(r["status_done"]):
            raise fail(f"{key}: {'+'.join(flags(r['status_done']))} after N")

    def extras(self, r, outs):
        idx = [i for i, ((_t, v), c) in enumerate(zip(outs, self.codes))
               if all(v != self.ref[k][c] for k in LEGAL_TABLES)]
        r["wrong"] = len(idx)
        r["first_wrong"] = idx[0] if idx else -1
        r["last_wrong"] = idx[-1] if idx else -1
        r["gt32"] = sum(1 for (_t, v), c in zip(outs, self.codes) if abs(v - self.ref[13][c]) > G6.ERR_LSB)

    def classify(self, st, outs_b, fault_stages, rec):
        tail = [(c, v) for c, (_t, v) in zip(self.codes[-TAIL:], outs_b[-TAIL:])]
        cls, rem, bad, n = G6.classify_shot(st["mask"], st["roving"], st["alarm"], tail, fault_stages, self.ref)
        b32, mx = G6.err_stats(tail, self.ref, n)
        rec.update({"class": cls, "removed": rem, "bad": bad, "n": n, "bad32": b32, "maxerr": mx})

    def flush(self, rec):
        r = rec["F"] = {"ts": now(), "slots": FLUSH_SLOTS}
        try:
            s = self.b.run(0, FLUSH_SLOTS, 0, 1, DRAIN)
            r["summary"] = s
            raw = self.b.read_out_raw(0, s["out_words"]) if s["out_words"] else b""
            r["stat"] = self.b.rsr_stat()
            r["n_out"], r["out_sha256"] = len(raw) // 4, sha(raw)
        except BoardError as e:
            r["error"] = str(e)

    def run(self, tag, shot, rec, health=False, both=False, save_raw=False):
        r = rec[tag] = {"ts": now()}
        r["status_before"] = self.b.status().status()
        nslots, n_valid = (NSLOTS_H, self.n_valid_h) if health else (len(self.words), self.n_valid)
        try:
            s = self.b.run(0, nslots, 0, 1, DRAIN)
        except BoardError as e:
            r["hang"], r["run_error"] = True, str(e)
            raise Reprogram(f"{shot} run {tag}: no RUN reply ({e})")
        r["summary"] = s
        n = min(s["out_words"], n_valid)
        raw = self.read(n, r, both)
        r["status_after"] = self.b.status().status()
        st = self.b.rsr_stat()
        ev = self.b.rsr_ev(0, min(R32.EV_MAX, st["nevents"])) if st["nevents"] else []
        outs = P.parse_out_words(raw)
        r.update(
            stat=st,
            events=[(x["stamp"], x["type"], x["stage"], x["cand"]) for x in ev],
            n_out=len(outs),
            out_sha256=sha(raw),
            hang=(len(outs) < n_valid or s["n_out"] < n_valid or s["out_words"] < n_valid),
            diff_ref12=sum(1 for (_t, v), c in zip(outs, self.codes) if v != self.ref[12][c]),
        )
        r["sem_idle"] = all(x["sem_idle"] and not x["injection"] and not x["observation"]
                            for x in (r["status_before"], r["status_after"]))
        if save_raw:
            (self.out / "shots").mkdir(parents=True, exist_ok=True)
            with gzip.GzipFile(self.out / "shots" / f"{shot}_{tag}.bin.gz", "wb", mtime=0) as gz:
                gz.write(raw)
        return r, outs

    def health(self, en, nact, tag, rec):
        self.b.rsr_cfg(en, self.dwell, clear=True)
        rec[tag + "_stat_before"] = self.b.rsr_stat()
        r, outs = self.run(tag, rec["shot"], rec, health=True, both=(tag == "H_en0"))
        st, s = r["stat"], r["summary"]
        ok = (
            not r["hang"] and len(outs) == self.n_valid_h and r.get("udp_equal", True)
            and all(v == self.ref[nact][c] for (_t, v), c in zip(outs, self.codes))
            and st["mask"] == 0 and st["mis"] == 0 and st["nevents"] == 0 and not st["alarm"]
            and s["mismatch"] == 0 and s["lat_err"] == 0 and s["underflow"] == 0
            and not s["fifo_ovf"] and not s["out_ovf"]
            and (st["roving"] is True)
        )
        r["ok"] = ok
        return ok

    def start_health(self, rec, k):
        rec["shot"] = f"start{k:02d}"
        try:
            ok0 = self.health(0, 13, "H_en0", rec)
            ok1 = self.health(1, 12, "H_en1", rec)
        except Reprogram as e:
            raise Stop(f"start health: {e}")
        rec["status_after"] = st = self.b.status().status()
        rec["sem_clean"] = obs_clean(st)
        return ok0 and ok1 and rec["sem_clean"]

    def confirm_repair(self, rec):
        rp = rec["repair"]
        rp["sem_S"], rp["status_S"] = self.sem("S", T_S)
        orep, rp["status_O"] = self.sem("O", T_O)
        rp["sem_O"] = orep + self.drain_report(orep, REPORT_WAIT_S)
        rp.update(parse_sem_report(rp["sem_O"]))
        why = []
        rp["report_tokens"] = [t.strip() for t in re.split(r"[\r\n]+", rp["sem_O"]) if t.strip()]
        extra = [t for t in rp["report_tokens"] if t not in REPORT_OK_TOKENS]
        if extra:
            why.append("4.1.2 report " + "/".join(extra[:12]))
        rp["status_after_report"] = st = self.b.status().status()
        if not obs_clean(st):
            why.append("4.1.3 after report " + state_text(st))
        if why:
            raise Unconfirmed("; ".join(why))
        self.flush(rec)
        try:
            ok = self.health(1, 12, "H", rec)
        except Reprogram as e:
            rec["post_health"] = False
            raise Unconfirmed(f"4.1.4 health run: {e}")
        rec["post_health"] = ok
        h = rec["H"]
        if not obs_clean(h["status_before"]):
            why.append("4.1.3 before health " + state_text(h["status_before"]))
        if not obs_clean(h["status_after"]):
            why.append("4.1.3 after health " + state_text(h["status_after"]))
        if not ok:
            why.append("4.1.4 health run failed")
        if why:
            raise Unconfirmed("; ".join(why))

    def do_shot(self, tg, rec):
        t0 = time.monotonic()
        sem_n = tg["sem_n"]
        self.b.rsr_cfg(1, self.dwell, clear=True)
        rec["stat_before"] = self.b.rsr_stat()
        self.inject(sem_n, rec, "inject")
        hang = False
        outs_b = []
        for tag in ("A", "B"):
            r, outs = self.run(tag, tg["shot"], rec, save_raw=False)
            if not r["sem_idle"]:
                raise Stop(f"{tg['shot']} run {tag}: SEM not idle during run")
            hang = hang or r["hang"]
            self.extras(r, outs)
            if tag == "B":
                outs_b = outs
        rec["hang"] = hang
        rA, rB = rec["A"], rec["B"]
        rec["diff12_A"] = rA["diff_ref12"]
        rec["wrong_A"], rec["wrong_B"] = rA["wrong"], rB["wrong"]
        rec["new_events_B"] = rB["stat"]["nevents"]
        rec["alarm_why"] = alarm_why_v4p(rA, rB)
        if hang:
            rec["class"] = "HANG"
        else:
            self.classify(rB["stat"], outs_b, tg["fault_stages"], rec)
        rec["label"] = label_of(rec)
        self.inject(sem_n, rec, "repair")
        self.confirm_repair(rec)
        rec["elapsed_s"] = round(time.monotonic() - t0, 2)


def row_of(tg, r):
    ev = lambda tag: ",".join(str(e[1]) for e in r.get(tag, {}).get("events", [])) or "-"  # noqa: E731
    stB = r.get("B", {}).get("stat", {})
    return {
        "shot": tg["shot"], "sem_n": tg["sem_n"], "group": tg["group"], "iter": tg["iter"],
        "class": r["class"], "class_ref": r.get("class_ref", "-"),
        "unconfirmed_why": r.get("unconfirmed_why", "-"),
        "removed": "+".join(str(j) for j in r.get("removed", [])) or "-",
        "bad": r.get("bad", "-"), "n": r.get("n", "-"), "bad32": r.get("bad32", "-"),
        "maxerr": r.get("maxerr", "-"), "hang": int(bool(r.get("hang"))),
        "diff12_A": r.get("diff12_A", "-"), "wrong_A": r.get("wrong_A", "-"),
        "wrong_B": r.get("wrong_B", "-"), "new_events_B": r.get("new_events_B", "-"),
        "ev_types_A": ev("A"), "ev_types_B": ev("B"), "alarm_why": r.get("alarm_why", "-"),
        "mask_B": f"{stB['mask']:04x}" if "mask" in stB else "-",
        "roving_B": int(stB["roving"]) if "roving" in stB else "-",
        "alarm_B": int(stB["alarm"]) if "alarm" in stB else "-",
        "flush_n_out": r.get("F", {}).get("n_out", "-"),
        "post_health": int(bool(r.get("post_health"))),
        "reprogram": int(bool(r.get("reprogram"))),
        "label": "U" if r["class"] in ("HANG", "REPAIR_UNCONFIRMED") else r.get("label", "-"),
        "first_wrong_A": r.get("A", {}).get("first_wrong", "-"),
        "last_wrong_A": r.get("A", {}).get("last_wrong", "-"),
        "first_wrong_B": r.get("B", {}).get("first_wrong", "-"),
        "last_wrong_B": r.get("B", {}).get("last_wrong", "-"),
        "gt32_A": r.get("A", {}).get("gt32", "-"),
        "gt32_B": r.get("B", {}).get("gt32", "-"),
        "mis_A": r.get("A", {}).get("stat", {}).get("mis", "-"),
        "mis_B": stB.get("mis", "-"),
        "notready_A": r.get("A", {}).get("stat", {}).get("notready", "-"),
        "elapsed_s": r.get("elapsed_s", "-"),
    }


def write_summary(out: Path, targets, recs: dict):
    rows = [row_of(tg, recs[tg["shot"]]) for tg in targets if tg["shot"] in recs]
    tsv = out / "v4ps_classes.tsv"
    with open(tsv, "w", encoding="utf-8", newline="\n") as f:
        f.write("\t".join(CLASS_COLS) + "\n")
        for r in rows:
            f.write("\t".join(str(r[c]) for c in CLASS_COLS) + "\n")
    lbl = Counter(r["label"] for r in rows)
    cls = Counter(r["class"] for r in rows)
    by_grp = {}
    for r in rows:
        g = r["group"]
        by_grp.setdefault(g, Counter())[r["label"]] += 1
    n_done = len(rows)
    n_u = lbl["U"]
    n_conf = n_done - n_u
    n_f = lbl["F_silent"] + lbl["F_alarm"]
    summary = {
        "n_done": n_done, "n_confirmed": n_conf, "n_unconfirmed": n_u,
        "labels": dict(sorted(lbl.items())),
        "classes": dict(sorted(cls.items())),
        "F_total": n_f,
        "F_rate": (n_f / n_conf) if n_conf else 0.0,
        "by_group": {g: dict(sorted(c.items())) for g, c in sorted(by_grp.items())},
    }
    (out / "v4ps_summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    return summary


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", required=True)
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--udp", default="enp4s0")
    ap.add_argument("--expect-usr", required=True)
    ap.add_argument("--expect-dna", default="")
    ap.add_argument("--targets", required=True)
    ap.add_argument("--bit", required=True)
    ap.add_argument("--prog-tcl", required=True)
    ap.add_argument("--vivado", default="/home/xdu/vivado18_3/Vivado/2018.3/bin/vivado")
    ap.add_argument("--out", required=True)
    ap.add_argument("--dwell", type=int, default=16)
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()

    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    jsonl = out / "shots.jsonl"

    targets = []
    with open(a.targets, "r", encoding="utf-8") as f:
        for r in csv.DictReader(f, delimiter="\t"):
            targets.append({
                "shot": r["shot"], "sem_n": r["sem_n"].upper(), "group": r["group"],
                "iter": r["iter"], "fault_stages": stages_of(r["iter"]),
            })
    if a.limit > 0:
        targets = targets[:a.limit]

    recs = {}
    if jsonl.exists():
        for ln in jsonl.read_text(encoding="utf-8").splitlines():
            if ln.strip():
                obj = json.loads(ln)
                if obj.get("kind") == "shot" and obj.get("complete"):
                    recs[obj["shot"]] = obj

    todo = [t for t in targets if t["shot"] not in recs]
    print(f"V4P4S {len(targets)} targets, {len(recs)} done, {len(todo)} to do; dwell={a.dwell} (256/pos) udp={a.udp}", flush=True)
    if not todo:
        s = write_summary(out, targets, recs)
        print("V4P4S ALL DONE", json.dumps(s["labels"]), flush=True)
        return 0

    def append_rec(obj):
        with open(jsonl, "a", encoding="utf-8") as f:
            f.write(json.dumps(obj, default=str) + "\n")

    def open_board_and_load():
        b = R32.RsrBoardV31(a.port, a.baud)
        p = b.check_ping()
        if p.get("usr_access") != a.expect_usr.lower():
            b.close()
            raise Stop(f"USR_ACCESS {p.get('usr_access')} != {a.expect_usr}")
        if a.expect_dna and p.get("dna") != a.expect_dna.lower():
            b.close()
            raise Stop(f"DNA {p.get('dna')} != {a.expect_dna}")
        rn = ScoutRunner(b, M.REF, out, a.dwell, udp_iface=a.udp)
        b.load_stim(rn.words)
        crc = b.crc_stim(0, len(rn.words))
        if crc != P.crc_words16(rn.words):
            b.close()
            raise Stop(f"stim CRC mismatch {crc:08x}")
        return b, rn

    b, rn = open_board_and_load()
    start_k = 0
    reprog_cnt = 0
    consec_u = 0
    total_u = sum(1 for r in recs.values() if r.get("label") == "U" or r.get("class") in ("HANG", "REPAIR_UNCONFIRMED"))

    try:
        srec = {"kind": "start_health", "ts": now()}
        if not rn.start_health(srec, start_k):
            append_rec(srec)
            raise Stop("initial start health failed")
        append_rec(srec)
        print(f"V4P4S start health ok (UDP==UART: {srec['H_en0'].get('udp_equal')})", flush=True)

        for idx, tg in enumerate(targets, 1):
            if tg["shot"] in recs:
                continue
            rec = {"kind": "shot", "shot": tg["shot"], "sem_n": tg["sem_n"], "group": tg["group"],
                   "iter": tg["iter"], "ts": now(), "reprogram": False, "complete": False}
            need_reprog = False
            try:
                rn.do_shot(tg, rec)
                rec["complete"] = True
                consec_u = 0
            except Unconfirmed as e:
                rec["class_ref"] = rec.get("class", "-")
                rec["class"] = "REPAIR_UNCONFIRMED"
                rec["unconfirmed_why"] = str(e)
                rec["label"] = "U"
                rec["reprogram"] = True
                rec["complete"] = True
                need_reprog = True
                consec_u += 1
                total_u += 1
            except Reprogram as e:
                rec["class"] = "HANG"
                rec["hang"] = True
                rec["unconfirmed_why"] = str(e)
                rec["label"] = "U"
                rec["reprogram"] = True
                rec["complete"] = True
                need_reprog = True
                consec_u += 1
                total_u += 1

            recs[tg["shot"]] = rec
            append_rec(rec)
            stB = rec.get("B", {}).get("stat", {})
            print(f"V4P4S SHOT {idx}/{len(targets)} {tg['shot']} {tg['sem_n']} {tg['group']:<11s} "
                  f"{rec['class']}/{rec['label']} mask={stB.get('mask', 0):04x} rov={int(stB.get('roving', 0))} "
                  f"alm={int(stB.get('alarm', 0))} why={rec.get('alarm_why', '-')} "
                  f"bad={rec.get('bad', '-')} bad32={rec.get('bad32', '-')} max={rec.get('maxerr', '-')} "
                  f"wrA={rec.get('wrong_A', '-')} wrB={rec.get('wrong_B', '-')} "
                  f"misA={rec.get('A', {}).get('stat', {}).get('mis', '-')} "
                  f"{rec.get('elapsed_s', '-')}s", flush=True)

            if idx % 20 == 0 or need_reprog:
                write_summary(out, targets, recs)

            if need_reprog:
                done_n = len(recs)
                u_limit = max(5, int(0.02 * done_n))
                if consec_u >= 3 or total_u >= u_limit or reprog_cnt >= 20:
                    raise Stop(f"unconfirmed stop: consec_u={consec_u} total_u={total_u} limit={u_limit} reprog={reprog_cnt}")
                reprog_cnt += 1
                print(f"V4P4S REPROGRAM #{reprog_cnt} after {tg['shot']} ({rec['class']}: {rec.get('unconfirmed_why', '')})", flush=True)
                b.close()
                reprogram_board(a.vivado, Path(a.prog_tcl), Path(a.bit), out / f"reprog_{reprog_cnt}.log")
                b, rn = open_board_and_load()
                start_k += 1
                srec = {"kind": "start_health", "ts": now(), "after_reprog": reprog_cnt}
                if not rn.start_health(srec, start_k):
                    append_rec(srec)
                    raise Stop(f"post-reprogram #{reprog_cnt} health failed")
                append_rec(srec)
                print(f"V4P4S post-reprogram #{reprog_cnt} health ok", flush=True)

    except Stop as e:
        print(f"V4P4S STOP: {e}", flush=True)
        write_summary(out, targets, recs)
        return 1
    finally:
        try:
            b.close()
        except Exception:
            pass

    s = write_summary(out, targets, recs)
    print(f"V4P4S DONE n={s['n_done']} confirmed={s['n_confirmed']} F={s['F_total']} ({100*s['F_rate']:.2f}%) labels={s['labels']}", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())

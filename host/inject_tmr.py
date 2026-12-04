# -*- coding: utf-8 -*-
"""Sequential (cumulative) CRAM injection runner for the TMR build
(docs/tmr_baseline/TMR工程方案_v0.md §3/§5, task 20261119-tmr-t45).  Derived from
host/inject_seq.py's SEM flow (same cumulative-trial semantics), adapted for the plain
cseu harness — the TMR top has NO DUT-side state registers:

  - faults are NOT repaired between shots: shot k runs with shots 1..k-1 still injected;
  - after the last shot every address is injected once more in REVERSE order (SEM essential-bit
    injection flips the bit, so the second flip restores it), then O enters observation and the
    report must show no essential-bit error;
  - per shot, ALL readable state the design actually exposes is recorded: the status word
    (sem_idle / injection / observation / essential / uncorrectable / fifo / heartbeat / run_busy /
    dna_valid) before and after the run, the run summary (n_in/n_out/mismatch/lat_err/underflow/
    fifo_ovf/out_ovf/crc), the raw outputs and their diff against the C1 golden table.  There is
    no RSR_STAT/RSR_SENT analog on this design — outcomes rely on output comparison + SEM
    status only (card states this explicitly; the v1inj --rsr-v1 omission does not apply).
  - outcome classes (plan §2.3, assigned from this ledger in analysis): MASKED_VOTE =
    output byte-equal to golden with the fault injected (single-domain fault masked by the vote);
    SDC = output differs; NE = output identical and the bit is intrinsically non-effective;
    NE_INH = marginal self-diff <= 32 words under the cumulative inherited state; UNC = SEM
    repair / health failure.

    python host/inject_tmr.py --port /dev/ttyACM0 --expect-usr c5e30001 \
        --targets <file> --out <dir> [--expect-dna <dna>] [--udp IFACE] [--m 1] \
        [--seq NAME] [--split <file> --expect-split-sha256 <sha>] [--limit N]

<file>: TSV, one ordered target per line: shot_name <TAB> sem_n <TAB> group (header line skipped).
sem_n may be '+'-joined (e.g. "C00417FB66+C00447074C"): every address is injected back-to-back
within the same observation window (multi-fault shot) before the run + read-back.
One invocation = one experiment of n cumulative shots + repair + health scan.

Per shot the record keeps: SEM I/N texts and status words, injection-done evidence, the run
summary, status words before/after the run, output SHA-256 and the raw outputs
(shots/<shot>_out.bin.gz), plus the diff against the golden table
(diff_golden = value mismatches, diff_stamps = stamp mismatches vs the latency-28 expectation).

Stop conditions (record kept, script exits nonzero): SEM uncorrectable, injection not done,
SEM not idle during runs, repair report with an essential-bit error, post-repair health not
equal to the golden table, harness/board errors.  There is deliberately no per-shot SEM S/O
report: those commands make the SEM repair the frame, which would break the cumulative
sequence; per-shot injection evidence is the SEM done handshake and the status pins, and the
reverse-order repair report at the end verifies every shot's frame.
"""
from __future__ import annotations

import argparse
import gzip
import hashlib
import os
import json
import re
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(REPO / "mapping"))
from cseu import proto as P  # noqa: E402
from cseu import stim as S  # noqa: E402
from cseu.board import Board, BoardError  # noqa: E402
import holdout_guard as HG  # noqa: E402

T_I, T_N, T_S, T_O = 3000, 3000, 3000, 8000          # ms, as inject.py
REPORT_WAIT_S = 6.0
REPORT_SETTLE_S = 0.5
T_INJ_S = 3.0
POLL_S = 0.005
LAT = 28                                            # TMR DUT_LATENCY (cseu_tmr_top)
DRAIN = LAT + 8                                     # same +8 margin as the C1/RSR runners
_LA_RE = re.compile(r"LA\s*([0-9A-Fa-f]{8,10})")
_BT_RE = re.compile(r"BT\s*([0-9A-Fa-f]{2,4})")
_WD_RE = re.compile(r"WD\s*([0-9A-Fa-f]{2,4})")
_PA_RE = re.compile(r"PA\s*([0-9A-Fa-f]{8})")


def now():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def sha(b: bytes) -> str:
    return hashlib.sha256(b).hexdigest()


def parse_sem_report(t: str) -> dict:
    """Same fields as inject.parse_sem_report (kept local so this file stands alone)."""
    las = _LA_RE.findall(t)
    la = las[-1].upper() if las else None
    wd, bt, pa = _WD_RE.search(t), _BT_RE.search(t), _PA_RE.search(t)
    lfa = None
    if la:
        raw = int(la, 16)
        lfa = (raw >> 14) & 0x3FFFF if raw > 0x5AE1 else raw
    return {"la": la, "la_lfa": lfa, "pa": pa.group(1).upper() if pa else None,
            "wd": int(wd.group(1), 16) if wd else None, "bt": int(bt.group(1), 16) if bt else None,
            "cor": "COR" in t.upper(), "fc40": "FC 40" in t.upper()}


def load_targets(path: Path):
    out = []
    for line in path.read_text(encoding="utf-8").splitlines():
        if not line.strip() or line.startswith("#") or line.lower().startswith("shot"):
            continue
        f = line.split("\t")
        out.append({"shot": f[0], "sem_n": f[1].upper(), "group": f[2] if len(f) > 2 else ""})
    for t in out:
        t["sem_ns"] = [s.strip() for s in t["sem_n"].split("+") if s.strip()]
    return out


class Seq:
    def __init__(self, a, log):
        self.a = a
        self.b = Board(a.port, a.baud, log=log)
        self.gold = S.golden()
        self.udp = None
        if a.udp:
            from cseu import udp as U
            self.U = U
            self.udp = U.iface_addrs(a.udp)
        self.tag = 0
        # stimulus slot range of this experiment (latency-28 image)
        words, where = S.layout(lat=LAT)
        if a.seq:
            if a.seq not in where:
                raise SystemExit("unknown sequence %r (have %s)" % (a.seq, sorted(where)))
            s0, c0 = where[a.seq]
            self.words = words[s0:s0 + c0]
            self.start = s0
        else:
            self.words = words
            self.start = 0
        self.n_slots = len(self.words)
        self.n_valid = sum(1 for w in self.words if (w >> 12) & 1)
        self.codes = [w & 0xFFF for w in self.words if (w >> 12) & 1]
        self.crc = P.crc_words16(self.words)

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

    # ---- DUT run + read-back ----
    def run_seq(self):
        """One RUN over this experiment's slots; returns (summary, raw output bytes)."""
        s = self.b.run(self.start, self.n_slots, 0, self.a.m, DRAIN)
        n = self.n_valid
        t = time.monotonic()
        if self.udp:
            self.tag = (self.tag + 1) & 0x3FFF
            raw, ust = self.U.udp_read_out(self.b, 0, n, 0x8000 | self.tag, *self.udp)
            udp_st = ust
        else:
            raw = self.b.read_out_raw(0, n)
            udp_st = None
        rd = {"read_s": round(time.monotonic() - t, 4), "udp": udp_st}
        if self.a.tmrd:
            rd["tmr_stat"] = self.b.tmr_stat()
        return s, raw, rd

    def diff_vs_golden(self, raw):
        """Mismatch counts of the outputs against the C1 golden table + stamp check."""
        outs = P.parse_out_words(raw)
        res = {"n_out": len(outs), "n_valid": self.n_valid,
               "len_ok": len(outs) == self.n_valid}
        if len(outs) != self.n_valid:
            return res
        res["diff_golden"] = sum(1 for (_st, v), c in zip(outs, self.codes) if v != self.gold[c])
        exp_st = S.expected_stamps(self.words, 0, self.n_slots, LAT)
        res["diff_stamps"] = sum(1 for (st, _v), e in zip(outs, exp_st) if st != (e & 0xFFFFF))
        res["stamp_mono"] = all(outs[i][0] <= outs[i + 1][0] for i in range(len(outs) - 1))
        return res

    def health(self, tag, rec, out_dir):
        """One run over the experiment's slots; outputs must equal the C1 golden exactly."""
        summ, raw, rd = self.run_seq()
        d = self.diff_vs_golden(raw)
        ok = (d["len_ok"] and d.get("diff_golden") == 0 and d.get("diff_stamps") == 0
              and summ["n_in"] == self.n_valid and summ["n_out"] == self.n_valid
              and not summ["mismatch"] and not summ["lat_err"]
              and not summ["underflow"] and not summ["fifo_ovf"] and not summ["out_ovf"])
        if self.a.tmrd:
            ts = rd.get("tmr_stat") or {}
            ok = ok and ts.get("flags") == 0 and ts.get("dis_cycles") == 0 \
                and ts.get("obs_cycles") == self.n_valid
        out = {"ok": ok, "summary": summ, "diff": d, "out_sha256": sha(raw), "read": rd}
        with gzip.GzipFile(out_dir / "shots" / ("%s_health_out.bin.gz" % tag), "wb", mtime=0) as gz:
            gz.write(raw)
        rec.setdefault("health", {})[tag] = out
        return ok


def main(argv=None) -> int:
    global LAT, DRAIN
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", required=True)
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--udp", default="", metavar="IFACE")
    ap.add_argument("--expect-usr", required=True)
    ap.add_argument("--expect-dna", default="")
    ap.add_argument("--targets", required=True, type=Path)
    ap.add_argument("--out", required=True, type=Path)
    ap.add_argument("--m", type=int, default=1)
    ap.add_argument("--seq", default="", help="run only this stimulus sequence (default: whole image)")
    ap.add_argument("--split", type=Path, default=None)
    ap.add_argument("--expect-split-sha256", default="")
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--latency", type=int, default=LAT,
                    help="DUT pipeline latency in ce clocks (default 28 = 13-stage TMR; Tc2-D = 14)")
    ap.add_argument("--golden-file", default="model/golden/c1_expected.hex",
                    help="golden output table used for health/diff checks")
    ap.add_argument("--expect-golden-sha256", default="")
    ap.add_argument("--tmrd", action="store_true",
                    help="TMR-D diagnostic build: expect PING magic CSET and read TMR_STAT after every RUN")
    a = ap.parse_args(argv)
    import hashlib
    os.environ["CSEU_GOLDEN_FILE"] = a.golden_file
    golden_sha = hashlib.sha256((S.ROOT / a.golden_file).read_bytes()).hexdigest()
    if a.expect_golden_sha256 and golden_sha != a.expect_golden_sha256.lower():
        print("SEQ SETUP_FAIL golden sha256 %s != %s" % (golden_sha, a.expect_golden_sha256), flush=True)
        return 4
    LAT = a.latency
    DRAIN = LAT + 8
    out = a.out
    (out / "shots").mkdir(parents=True, exist_ok=True)
    targets = load_targets(a.targets)
    if not targets:
        print("SEQ SETUP_FAIL no targets in %s" % a.targets, flush=True)
        return 4
    if a.limit:
        targets = targets[:a.limit]
    split_map, split_sha = {}, ""
    if a.split:
        try:
            split_map, split_sha = HG.load_split(a.split, a.expect_split_sha256)
            guard = HG.check_targets([s for t in targets for s in t["sem_ns"]], split_map, REPO)
        except HG.HoldoutRefused as e:
            print("SEQ SETUP_FAIL hold-out guard: %s" % e, flush=True)
            return 4
    else:
        guard = {"note": "no --split given; hold-out guard NOT applied"}
    xlog = (out / "xfer.jsonl").open("a", encoding="utf-8")
    jpath = out / "seq.jsonl"
    done = set()
    if jpath.exists():
        for x in jpath.read_text(encoding="utf-8").splitlines():
            if x.strip():
                r = json.loads(x)
                if r.get("kind") == "shot" and r.get("device", {}).get("class") in (None, "OK"):
                    done.add(r["shot"])
    todo = [t for t in targets if t["shot"] not in done]
    man = {"created": now(), "targets": str(a.targets), "targets_sha256": sha(a.targets.read_bytes()),
           "split_sha256": split_sha or None, "guard": guard, "m": a.m, "latency": LAT,
           "seq": a.seq or "all", "n_slots": None, "starts": []}
    (out / "manifest.json").write_text(json.dumps(man, indent=1), encoding="utf-8")
    man["starts"].append({"ts": now(), "todo": [t["shot"] for t in todo]})
    (out / "manifest.json").write_text(json.dumps(man, indent=1), encoding="utf-8")
    if not todo:
        print("SEQ nothing to do (%d shots recorded)" % len(done), flush=True)
        return 2
    sq = Seq(a, lambda d: xlog.write(json.dumps(d) + "\n"))
    man["n_slots"] = sq.n_slots
    man["n_valid"] = sq.n_valid
    (out / "manifest.json").write_text(json.dumps(man, indent=1), encoding="utf-8")
    rec = {"kind": "experiment", "ts": now(), "targets": targets, "shots": [], "device": {}, "task": {}}
    try:
        # ---- setup: ping (CSEU v1, or CSET v1 with --tmrd), stimulus CRC ----
        ping = sq.b.ping()
        rec["ping"] = ping
        magic = "CSET" if a.tmrd else "CSEU"
        if ping.get("magic") != magic or ping.get("version") != 1:
            print("SEQ SETUP_FAIL ping %s (expected %s v1: wrong bitstream?)" % (ping, magic), flush=True)
            return 4
        if ping["usr_access"] != a.expect_usr.lower():
            print("SEQ SETUP_FAIL USR_ACCESS %s != %s" % (ping["usr_access"], a.expect_usr), flush=True)
            return 4
        if ping["latency"] != LAT:
            print("SEQ SETUP_FAIL latency %s != %s (TMR build is %d)" % (ping["latency"], LAT, LAT), flush=True)
            return 4
        if a.expect_dna and ping["dna"] != a.expect_dna.lower():
            print("SEQ SETUP_FAIL DNA %s != %s" % (ping["dna"], a.expect_dna), flush=True)
            return 4
        t = time.monotonic()
        sq.b.load_stim(sq.words)
        rec["load_s"] = round(time.monotonic() - t, 3)
        crc_ok = sq.b.crc_stim(sq.start, sq.n_slots) == sq.crc
        if not crc_ok:
            sq.b.load_stim(sq.words)
            crc_ok = sq.b.crc_stim(sq.start, sq.n_slots) == sq.crc
        if not crc_ok:
            print("SEQ SETUP_FAIL stimulus CRC wrong after load", flush=True)
            return 4
        # ---- health pre: outputs vs C1 golden ----
        if not sq.health("pre", rec, out):
            print("SEQ SETUP_FAIL health pre failed -> reprogram", flush=True)
            rec["device"]["class"] = "HEALTH_PRE_FAIL"
            with jpath.open("a", encoding="utf-8") as f:
                f.write(json.dumps(rec) + "\n")
            return 1
        print("SEQ health pre ok", flush=True)
        # ---- cumulative shots ----
        n_done = 0
        for i, tg in enumerate(todo, 1):
            shot = {"kind": "shot", "idx": i, "shot": tg["shot"], "sem_n": tg["sem_n"],
                    "group": tg["group"], "ts": now(), "t": {}, "device": {}, "task": {}}
            m0 = time.monotonic()
            dev, task = shot["device"], shot["task"]

            def mark(k):
                shot["t"][k] = round(time.monotonic() - m0, 4)

            dev["sem_I"], st = sq.sem("I", T_I)
            mark("I_reply")
            dev["status_after_I"] = st
            if st["uncorrectable"]:
                dev["class"] = "SEM_UNCORRECTABLE"
                with jpath.open("a", encoding="utf-8") as f:
                    f.write(json.dumps(shot) + "\n")
                print("STOP SEM uncorrectable before shot %s -> reprogram" % tg["shot"], flush=True)
                return 1
            dev["injects"] = []
            inj_done = True
            for sem_n in tg["sem_ns"]:
                ij = {"sem_n": sem_n}
                dev["injects"].append(ij)
                try:
                    ij["sem_N"], st = sq.sem("N " + sem_n, T_N)
                    ij["inject_ack"] = True
                    ij["status_after_N"] = st
                except BoardError as e:
                    ij["inject_ack"] = False
                    ij["sem_N_error"] = str(e)
                mark("N_reply")
                if ij["inject_ack"]:
                    ij["done"], ij["sem_N_done"], ij["status_N_done"] = sq.wait_injection_done(ij["sem_N"], T_INJ_S)
                    mark("N_done")
                else:
                    ij["done"] = False
                if not ij["done"]:
                    inj_done = False
                    break
            shot["t"]["inj_s"] = round(shot["t"]["N_done"] - shot["t"]["N_reply"], 4)
            last = dev["injects"][-1]
            dev["sem_N"], dev["sem_N_done"] = last["sem_N"], last.get("sem_N_done")
            dev["status_after_N"], dev["status_N_done"] = last.get("status_after_N"), last.get("status_N_done")
            dev["inject_ack"] = all(x["inject_ack"] for x in dev["injects"])
            if not inj_done:
                dev["class"] = "INVALID_SEM"
                dev["invalid_reason"] = "injection_not_done" if dev["inject_ack"] else "N_error"
                with jpath.open("a", encoding="utf-8") as f:
                    f.write(json.dumps(shot) + "\n")
                print("STOP invalid injection %s -> reprogram (previous faults still in!)" % tg["shot"], flush=True)
                return 1
            # ---- run + read-back (no repair) ----
            try:
                dev["status_before_run"] = sq.b.status().status()
                summ, raw, rd = sq.run_seq()
                mark("run_end")
                dev["status_after_run"] = sq.b.status().status()
                dev["runs_in_idle"] = all(x["sem_idle"] and not x["injection"] and not x["observation"]
                                          for x in (dev["status_before_run"], dev["status_after_run"]))
                task["summary"] = summ
                task["read"] = rd
                task["out_sha256"] = sha(raw)
                task["diff"] = sq.diff_vs_golden(raw)
                task["store"] = "raw"
                with gzip.GzipFile(out / "shots" / ("%s_out.bin.gz" % tg["shot"]), "wb", mtime=0) as gz:
                    gz.write(raw)
            except BoardError as e:
                dev["class"] = "HARNESS_ERROR"
                dev["harness_error"] = str(e)
                mark("run_end")
            shot["t"]["shot_s"] = round(time.monotonic() - m0, 4)
            # ---- validity ----
            # No per-shot SEM report: S/O would make the SEM repair the still-injected faults and
            # break the cumulative sequence (see module docstring).  Injection evidence per shot is
            # the SEM done handshake plus status pins; frame-level proof comes from the reverse-order
            # repair report and the post-repair health scan at the end of the experiment.
            reason = None
            if dev.get("runs_in_idle") is False:
                reason = "sem_not_idle_during_runs"
            if reason:
                dev["class"] = dev.get("class") or "INVALID_SEM"
                dev["invalid_reason"] = reason
            with jpath.open("a", encoding="utf-8") as f:
                f.write(json.dumps(shot) + "\n")
            n_done += 1
            d = task.get("diff", {})
            print("SHOT %d/%d %s %s n_out=%s diff_golden=%s diff_stamps=%s shot=%.2fs %s" % (
                i, len(todo), tg["shot"], tg["sem_n"], d.get("n_out"), d.get("diff_golden"),
                d.get("diff_stamps"), shot["t"]["shot_s"], dev.get("class", "")), flush=True)
            if dev.get("class") in ("INVALID_SEM", "HARNESS_ERROR", "SEM_UNCORRECTABLE"):
                return 1
        # ---- repair: reverse order, flip each address back ----
        rep = {"kind": "repair", "ts": now(),
               "order": [s for tg in reversed(targets) for s in reversed(tg["sem_ns"])], "steps": []}
        ok = True
        for tg in reversed(targets):
            for sem_n in reversed(tg["sem_ns"]):
                step = {"shot": tg["shot"], "sem_n": sem_n, "ts": now()}
                try:
                    step["sem_I"], st = sq.sem("I", T_I)
                    step["status_I"] = st
                    step["sem_N"], st = sq.sem("N " + sem_n, T_N)
                    step["inject_ack"] = True
                    step["status_N"] = st
                    done_, step["sem_N_done"], step["status_done"] = sq.wait_injection_done(step["sem_N"], T_INJ_S)
                    step["done"] = done_
                except BoardError as e:
                    step["error"] = str(e)
                    done_ = False
                rep["steps"].append(step)
                if not done_:
                    ok = False
        # ---- observation: the report must show no essential-bit error ----
        try:
            rep["sem_S"], st = sq.sem("S", T_S)
            rep["status_S"] = st
            orep, st = sq.sem("O", T_O)
            more = sq.drain_report(orep, REPORT_WAIT_S)
            rep["sem_O"] = orep + more
            rep.update(parse_sem_report(orep + more))
            rep["status_O"] = st
        except BoardError as e:
            rep["sem_O_error"] = str(e)
            ok = False
        rep["clean"] = ok and not rep.get("la")
        with jpath.open("a", encoding="utf-8") as f:
            f.write(json.dumps(rep) + "\n")
        if not rep["clean"]:
            rec["device"]["class"] = "RECOVERY_FAIL"
            with jpath.open("a", encoding="utf-8") as f:
                f.write(json.dumps(rec) + "\n")
            print("STOP repair incomplete (SEM LA %s) -> reprogram" % rep.get("la"), flush=True)
            return 1
        # ---- post-repair health ----
        if not sq.health("post", rec, out):
            rec["device"]["class"] = "RECOVERY_FAIL"
            with jpath.open("a", encoding="utf-8") as f:
                f.write(json.dumps(rec) + "\n")
            print("STOP post-repair health failed -> reprogram", flush=True)
            return 1
        print("SEQ repair ok + health post ok", flush=True)
        rec["device"]["class"] = "OK"
        rec["task"]["n_shots"] = n_done
        with jpath.open("a", encoding="utf-8") as f:
            f.write(json.dumps(rec) + "\n")
    except (BoardError, OSError) as e:
        rec["device"]["class"] = "HARNESS_ERROR"
        rec["device"]["harness_error"] = "%s: %s" % (type(e).__name__, e)
        with jpath.open("a", encoding="utf-8") as f:
            f.write(json.dumps(rec) + "\n")
        print("STOP harness error: %s: %s -> reprogram (faults may still be in!)" % (type(e).__name__, e),
              flush=True)
        return 1
    finally:
        sq.b.close()
        xlog.close()
    print("SEQ DONE shots=%d" % n_done, flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())

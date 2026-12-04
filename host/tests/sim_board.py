# -*- coding: utf-8 -*-
"""Software stand-in for the CSEU board, to dry-run host/inject.py and host/calib_compare.py
without hardware (D028, D030).  Not a model of the FPGA: the fault behaviour is taken from a
prediction file (the outputs a flipped bit "would" give), so a dry run only checks the host logic,
the record format and the verdict, never the hardware semantics.

The SEM timing follows what task 20261110-lab-calib1 measured on the board (D029):
  - the reply to a SEM command ends after 2 ms without SEM output; after N the SEM prints "SC 10"
    and is silent while it injects, so the N reply ends at "SC 10";
  - the injection completes --inj-ms after the N reply (board: 20-90 ms); only then is the bit
    flipped (the runs see the fault) and "SC 00", "I> " are printed;
  - commands sent while the SEM injects get an empty reply and are executed after the injection,
    their output waits for SEM_READ;
  - an O sent with the SEM in Idle has the whole repair report in its reply.
Time is simulated: each board call advances a clock, and inject.py's time.sleep / time.monotonic
use that clock, so a dry run is fast and repeatable.

    python host/tests/sim_board.py --task <task dir> --out <campaign dir> --assume f1|f0
           --split <subclass_bits.tsv.gz> --expect-split-sha256 H [--inj-ms 50]
           [--la-wrong SEM_N] [--wrong-bit] [--fail-sem-i K] [--fail-read K] [--stuck-injection SEM_N]
           [--shots <shots.tsv>] [--store full|compact] [--synthetic] [--no-compare]

Runs host/inject.py (the one found first on sys.path; host/ by default) with Board replaced by
SimBoard, restarting it on exit 1 the way the task's wrapper does (a restart = a new board =
reprogramming), then host/calib_compare.py.
  --la-wrong        the first O report for that target names the next frame (E1)
  --wrong-bit       every target behaves like another target (a mapping error)
  --fail-sem-i K    the K-th SEM I command raises a board error (once)
  --fail-read K     the K-th output read raises OSError (once)
  --stuck-injection the first N for that target never finishes
  --shots           shot list to run instead of <task dir>/shots.tsv (a campaign batch)
  --store           passed to inject.py (compact: the campaign storage, D033)
  --synthetic       bits without a prediction get a made-up behaviour from SHA-256(sem_n): one in
                    five a static fault (value ^ 1 on some codes), one in five a dynamic one (value
                    ^ 2 on some codes in odd output slots only), the rest none
  --no-compare      do not run host/calib_compare.py (campaign batches: host/campaign_summary.py)
  --e5              passed to inject.py: E5 image and the third run (FREEZE_v1 E5; task 20261111-lab-h1)
"""
from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import struct
import sys
import types
from pathlib import Path

HERE = Path(__file__).resolve().parent
HOST = HERE.parent
if str(HOST) not in sys.path:
    sys.path.append(str(HOST))
from cseu import proto as P  # noqa: E402
from cseu import stim as S  # noqa: E402
from cseu.board import BoardError  # noqa: E402

ST = {n: i for i, n in enumerate(P.ST_BITS)}
CALL_S, RUN_S, READ_S = 0.004, 0.006, 0.07


class Clock:
    t = 1000.0

    @classmethod
    def monotonic(cls):
        return cls.t

    @classmethod
    def sleep(cls, s):
        cls.t += max(0.0, float(s))


class SimBoard:
    preds = {}
    assume = "f1"
    inj_s = 0.05
    la_wrong, la_wrong_done = set(), set()
    stuck, stuck_done = set(), set()
    wrong_bit = False
    synthetic = False
    fail_sem_i = fail_read = 0
    n_sem_i = n_read = 0
    usr, dna = 0xC5E10004, 0x048752044E16854

    def __init__(self, port, baud=115200, timeout_s=10.0, log=None):
        self.stim = [0] * 65536
        self.out = [0] * 65536
        self.mode = "observation"           # after programming the SEM observes
        self.busy_until = None              # injection in progress until this time
        self.pending = None                 # the bit being injected
        self.fault = None                   # the bit flipped in CRAM
        self.cur = 0
        self.queue = []
        self.tx = ""
        self.golden = S.golden()

    def close(self):
        pass

    # ---- time and SEM state
    def _advance(self, dt):
        Clock.t += dt
        if self.busy_until is not None and Clock.t >= self.busy_until:
            self.busy_until = None
            self.fault, self.pending = self.pending, None
            self.mode = "idle"
            self.tx += "SC 00\rI> "
            for cmd in self.queue:
                self.tx += self._exec(cmd)
            self.queue = []

    def _st(self):
        st = 1 << ST["dna_valid"] | 1 << ST["heartbeat_seen"]
        if self.busy_until is not None:
            st |= 1 << ST["injection"]
        elif self.mode == "idle":
            st |= 1 << ST["sem_idle"]
        elif self.mode == "observation":
            st |= 1 << ST["observation"]
        return st

    def _rep(self, payload=b""):
        return P.Reply(0x90, self._st(), payload, True)

    def _exec(self, cmd):
        if cmd == "I":
            self.mode = "idle"
            return "I\rSC 00\rI> "
        if cmd.startswith("N "):
            if self.mode != "idle":
                return "N\r"
            addr = cmd[2:].upper()
            self.cur = int(addr, 16)
            self.pending = addr
            self.mode = "injection"
            stuck = addr in self.stuck and addr not in self.stuck_done
            if stuck:
                self.stuck_done.add(addr)
            self.busy_until = float("inf") if stuck else Clock.t + self.inj_s
            return "N %s\rSC 10\r" % addr
        if cmd == "S":
            idle = self.mode == "idle"
            return "S\rMF 00005AE1\rSN 00\rSC %s\rFC 40\rFS 09\r%s> " % ("00" if idle else "02", "I" if idle else "O")
        if cmd == "O":
            self.mode = "observation"
            if self.fault is None:
                return "O\rSC 02\rO> "
            n = self.cur
            lfa, wd, bt = (n >> 12) & 0x3FFFF, (n >> 5) & 0x7F, n & 0x1F
            if self.fault in self.la_wrong and self.fault not in self.la_wrong_done:
                self.la_wrong_done.add(self.fault)
                lfa += 1
            self.fault = None
            return ("O\rSC 02\rO> \rSC 04\rSED OK\rPA %08X\rLA %08X\rWD %02X BT %02X\rCOR\rWD %02X BT %02X\rEND\r"
                    "FC 40\rSC 08\rFC 40\rSC 02\rO> " % (lfa, lfa, wd, bt, wd, bt))
        return "?\r"

    # ---- harness commands
    def ping(self):
        self._advance(CALL_S)
        return {"magic": "CSEU", "version": 1, "iterations": 13, "out_width": 12, "latency": 15,
                "usr_access": "%08x" % self.usr, "dna": "%015x" % self.dna, "dna_valid": True,
                "stim_aw": 16, "out_aw": 16, "baud_div": 868, "clk_mhz": 100}

    def load_stim(self, words, base=0):
        self._advance(0.18 * (len(words) // 1024 + 1))
        self.stim[base:base + len(words)] = words

    def crc_stim(self, base, count):
        self._advance(CALL_S)
        return P.crc_words16(self.stim[base:base + count])

    def _value(self, code, k=0):
        if self.fault is not None:
            key = self.fault
            if key not in self.preds:
                if not self.synthetic:
                    return self.golden[code]
                h = int(hashlib.sha256(key.encode()).hexdigest()[:8], 16)
                if h % 5 == 0 and (code * 7 + h) % 53 == 0:
                    return self._s12((self.golden[code] & 0xFFF) ^ 1)
                if h % 5 == 1 and code % 89 == h % 89 and k % 2:
                    return self._s12((self.golden[code] & 0xFFF) ^ 2)
                return self.golden[code]
            if self.wrong_bit:
                keys = sorted(self.preds)
                key = keys[(keys.index(key) + 1) % len(keys)]
            d = self.preds[key][self.assume]
            if str(code) in d:
                return d[str(code)]
        return self.golden[code]

    @staticmethod
    def _s12(u):
        return u - 0x1000 if u & 0x800 else u

    def run(self, start, count, out_base, m, drain):
        self._advance(RUN_S)
        k, vals, mism = 0, [], 0
        for slot in range(start, start + count):
            w = self.stim[slot]
            if not (w >> 12) & 1:
                continue
            v = self._value(w & 0xFFF, out_base + k)
            mism += v != self.golden[w & 0xFFF]
            stamp = slot - start + 1 + S.LATENCY
            word = (stamp & 0xFFFFF) << 12 | (v & 0xFFF)
            self.out[out_base + k] = word
            vals.append(word)
            k += 1
        return {"n_in": k, "n_out": k, "mismatch": mism, "lat_err": 0, "underflow": 0, "ce_count": count * m,
                "clk_count": count * m + drain, "crc": "%08x" % P.crc_out_words(vals), "out_words": k,
                "fifo_ovf": False, "out_ovf": False}

    def read_out_raw(self, base, count):
        self._advance(READ_S)
        SimBoard.n_read += 1
        if SimBoard.n_read == self.fail_read:
            raise OSError("serial port vanished (simulated)")
        return b"".join(struct.pack("<I", w) for w in self.out[base:base + count])

    def sem(self, cmd, timeout_ms=2000):
        self._advance(CALL_S)
        if cmd == "I":
            SimBoard.n_sem_i += 1
            if SimBoard.n_sem_i == self.fail_sem_i:
                raise BoardError("reply timeout (0 of 6 bytes) (simulated)")
        if self.busy_until is not None:      # the SEM is injecting: the command waits, the reply is empty
            self.queue.append(cmd)
            return self._rep(b"")
        return self._rep(self._exec(cmd).encode())

    def sem_read(self):
        self._advance(CALL_S)
        p, self.tx = self.tx, ""
        return self._rep(p.encode())

    def status(self):
        self._advance(CALL_S)
        return self._rep(b"\x00" * 8)


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--task", required=True, type=Path)
    ap.add_argument("--out", required=True, type=Path)
    ap.add_argument("--assume", choices=("f1", "f0"), default="f1")
    ap.add_argument("--split", required=True)
    ap.add_argument("--expect-split-sha256", required=True)
    ap.add_argument("--inj-ms", type=float, default=50.0)
    ap.add_argument("--la-wrong", default="")
    ap.add_argument("--wrong-bit", action="store_true")
    ap.add_argument("--fail-sem-i", type=int, default=0)
    ap.add_argument("--fail-read", type=int, default=0)
    ap.add_argument("--stuck-injection", default="")
    ap.add_argument("--shots", type=Path)
    ap.add_argument("--store", choices=("full", "compact"), default="full")
    ap.add_argument("--synthetic", action="store_true")
    ap.add_argument("--no-compare", action="store_true")
    ap.add_argument("--e5", action="store_true")
    a = ap.parse_args(argv)
    with gzip.open(a.task / "predictions.jsonl.gz", "rt", encoding="utf-8") as f:
        for ln in f:
            p = json.loads(ln)
            SimBoard.preds[p["sem_n"].upper()] = p
    SimBoard.assume = a.assume
    SimBoard.inj_s = a.inj_ms / 1000.0
    SimBoard.la_wrong = {a.la_wrong.upper()} if a.la_wrong else set()
    SimBoard.stuck = {a.stuck_injection.upper()} if a.stuck_injection else set()
    SimBoard.wrong_bit = a.wrong_bit
    SimBoard.fail_sem_i, SimBoard.fail_read = a.fail_sem_i, a.fail_read
    SimBoard.synthetic = a.synthetic
    import inject
    inject.Board = SimBoard
    inject.time = types.SimpleNamespace(monotonic=Clock.monotonic, sleep=Clock.sleep)
    print("SIM inject.py %s" % inject.__file__, flush=True)
    args = ["--port", "SIM", "--expect-usr", "c5e10004", "--expect-dna", "048752044e16854",
            "--shots", str(a.shots or a.task / "shots.tsv"), "--split", a.split,
            "--expect-split-sha256", a.expect_split_sha256, "--out", str(a.out), "--store", a.store]
    if a.e5:
        args.append("--e5")
    for k in range(20):
        rc = inject.main(args)
        print("SIM inject rc=%d (start %d)" % (rc, k + 1), flush=True)
        if rc != 1:
            break
    if a.no_compare:
        return rc
    import calib_compare
    return calib_compare.main(["--camp", str(a.out), "--task", str(a.task), "--out", str(a.out / "compare.json")])


if __name__ == "__main__":
    sys.exit(main())

# -*- coding: utf-8 -*-
"""Simulated-board dry run of the unprotected 12-stage baseline injection flow (no hardware;
task 20261202-u12-a).  NOT a model of the FPGA: a protocol- and record-level stand-in derived from
host/tests/sim_scd_inject.py with the plain cseu_harness personality (PING magic CSEU, ITER field 13,
latency 14, no TMR_STAT).  host/inject_tmr.py runs unchanged (without --tmrd), one invocation per shot
as in campaigns/20261202-u12-a/task/run_u12_a.sh step 9, then analysis/unp12/u12_ledger.py.

Synthetic behaviours, chosen from SHA-256(sem_n) unless --force gives one for every shot:
  N       no visible effect
  F       value errors on 12 phase codes (9 of 1 LSB, 3 of 40 LSB)
  Fcount  the run returns one output fewer (n_out and the read-back short by one word)
  Fstamp  lat_err set in the RUN summary (outputs golden)
  Fproto  underflow set in the RUN summary (outputs golden)
  U       the injection never completes (SimBoard "stuck"): inject_tmr.py exits 1
The ledger must label them N, F (err_value), F (err_count, f_gt32 len), F (err_stamp), F (err_proto), U.

    python host/tests/sim_u12_inject.py --targets <u12 targets.tsv> --out <dir> --from 1 --to 40 \
           [--ledger-out <dir>] [--force N|F|Fcount|Fstamp|Fproto|U]
Last line "SIM_U12 DONE ok shots <n>" when every shot's ledger label equals its behaviour.
"""
from __future__ import annotations

import argparse
import hashlib
import sys
import types
from pathlib import Path

HERE = Path(__file__).resolve().parent
HOST = HERE.parent
REPO = HOST.parent
sys.path.insert(0, str(HOST))
sys.path.insert(0, str(HERE))
from cseu import udp as UDP  # noqa: E402
import inject_tmr  # noqa: E402
from sim_board import Clock, CALL_S  # noqa: E402
from sim_scd_inject import SimScdBoard, fake_iface_addrs, fake_udp_read_out, read_targets  # noqa: E402

USR = 0xC5EC0001
KINDS = ("N", "F", "Fcount", "Fstamp", "Fproto", "U")
EXPECT = {"N": ("N", ""), "F": ("F", "value"), "Fcount": ("F", "count"), "Fstamp": ("F", "stamp"),
          "Fproto": ("F", "proto"), "U": ("U", "")}


class SimU12Board(SimScdBoard):
    """Plain cseu_harness personality: CSEU magic, ITER 13 in PING, no TMR_STAT."""
    usr = USR

    def ping(self):
        p = super().ping()
        p.update(magic="CSEU", iterations=13)
        return p

    def tmr_stat(self):
        raise AssertionError("TMR_STAT must not be read on the u12 build")

    def run(self, start, count, out_base, m, drain):
        k = self._behaviour().get("kind")
        s = super().run(start, count, out_base, m, drain)
        self.short = k == "Fcount"
        if self.short:
            s["n_out"] -= 1
            s["out_words"] -= 1
        if k == "Fstamp":
            s["lat_err"] = 1
        if k == "Fproto":
            s["underflow"] = 1
        return s

    def read_out_raw(self, base, count):
        raw = super().read_out_raw(base, count)
        return raw[:-4] if getattr(self, "short", False) and self.fault is not None else raw


def behaviour(sem_n, force):
    if force:
        return force
    q = int(hashlib.sha256(sem_n.encode()).hexdigest()[:8], 16) % 20
    return "N" if q < 11 else "F" if q < 15 else "Fcount" if q < 16 else "Fstamp" if q < 17 \
        else "Fproto" if q < 18 else "U" if q < 19 else "N"


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--targets", required=True, type=Path)
    ap.add_argument("--out", required=True, type=Path)
    ap.add_argument("--from", dest="lo", type=int, default=1)
    ap.add_argument("--to", dest="hi", type=int, default=40)
    ap.add_argument("--ledger-out", type=Path)
    ap.add_argument("--force", choices=KINDS)
    a = ap.parse_args(argv)
    rows = [r for r in read_targets(a.targets) if a.lo <= int(r["idx"]) <= a.hi]
    if not rows:
        print("SIM_U12 FAIL no target rows")
        return 1
    exp = a.out / "exp"
    exp.mkdir(parents=True, exist_ok=True)
    inject_tmr.Board = SimU12Board
    inject_tmr.time = types.SimpleNamespace(monotonic=Clock.monotonic, sleep=Clock.sleep)
    UDP.iface_addrs = fake_iface_addrs
    UDP.udp_read_out = fake_udp_read_out
    want = {}
    for row in rows:
        d = exp / row["shot"]
        if d.exists():
            print("SIM_U12 FAIL %s already exists" % d)
            return 1
        (d / "shots").mkdir(parents=True)
        grp = "%s|%s|%s" % (row["subclass"], row["stage"], row["iter"])
        (d / "target.tsv").write_text("shot\tsem_n\tgroup\n%s\t%s\t%s\n" % (row["shot"], row["sem_n"], grp),
                                      encoding="utf-8")
        kind = behaviour(row["sem_n"], a.force)
        want[row["shot"]] = kind
        SimU12Board.behaviors = {row["sem_n"].upper(): {"kind": kind, "flags": 0}}
        SimU12Board.stuck = {row["sem_n"].upper()} if kind == "U" else set()
        SimU12Board.stuck_done = set()
        args = ["--port", "SIM", "--expect-usr", "c5ec0001", "--expect-dna", "048752044e16854",
                "--latency", "14", "--golden-file", "model/golden/tmr12_expected.hex",
                "--expect-golden-sha256", "22208d0547259bbe50c6a962883fb4e859332f40b301100ed287ad093a6092d4",
                "--udp", "sim0", "--m", "1", "--targets", str(d / "target.tsv"), "--out", str(d)]
        rc = inject_tmr.main(args)
        if rc not in (0, 1) or (rc == 1) != (kind == "U"):
            print("SIM_U12 FAIL rc %d for behaviour %s at %s" % (rc, kind, row["shot"]))
            return 1
    print("SIM_U12 injections %d (%s)" % (len(rows), " ".join("%s %d" % (k, sum(v == k for v in want.values()))
                                                                for k in KINDS)))
    if not a.ledger_out:
        print("SIM_U12 DONE ok shots %d (no ledger)" % len(rows))
        return 0
    sys.path.insert(0, str(REPO / "analysis" / "unp12"))
    import u12_ledger as L
    a.ledger_out.mkdir(parents=True, exist_ok=True)
    rc = L.main(["u12_ledger.py", "--targets", str(a.targets), "--exp", str(exp), "--from", str(a.lo),
                 "--to", str(a.hi), "--golden-raw-sha256",
                 "161c0f4179dcf36394adca04fe9cef03f1a8aeca427741d2a25892eab432d773",
                 "--repo", str(REPO), "--out", str(a.ledger_out)])
    if rc:
        print("SIM_U12 FAIL ledger rc %d" % rc)
        return 1
    lines = (a.ledger_out / "shot_table.tsv").read_text(encoding="utf-8").splitlines()
    hdr = lines[0].split("\t")
    bad = []
    for ln in lines[1:]:
        r = dict(zip(hdr, ln.split("\t")))
        lab, flag = EXPECT[want[r["shot"]]]
        ok = r["label"] == lab
        if ok and flag:
            ok = r["err_" + flag] == "1" and all(r["err_" + f] == "0" for f in ("value", "count", "stamp", "proto")
                                                  if f != flag and not (flag == "count" and f == "value"))
        if ok and lab == "N":
            ok = r["max_abs_lsb"] == "0" and r["n_err_words"] == "0"
        if ok and want[r["shot"]] == "F":
            # 40 LSB added to the unsigned 12-bit code; near the wrap the signed error is larger
            ok = int(r["max_abs_lsb"]) > 32 and r["f_gt32"] == "1" and r["n_err_words"] != "0"
        if ok and want[r["shot"]] == "Fcount":
            ok = r["f_gt32"] == "len"
        if not ok:
            bad.append("%s want %s got %s %s" % (r["shot"], want[r["shot"]], r["label"],
                                                 " ".join("%s=%s" % (k, r[k]) for k in ("err_value", "err_count",
                                                          "err_stamp", "err_proto", "max_abs_lsb", "f_gt32"))))
    for b in bad:
        print("SIM_U12 MISMATCH " + b)
    if bad:
        print("SIM_U12 DONE FAIL %d of %d" % (len(bad), len(rows)))
        return 1
    print("SIM_U12 DONE ok shots %d" % len(rows))
    return 0


if __name__ == "__main__":
    sys.exit(main())

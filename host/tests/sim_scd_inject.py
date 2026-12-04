# -*- coding: utf-8 -*-
"""Sc-D simulated-board dry run for the phase A injection flow (no hardware).

This is not a model of the FPGA.  It is a protocol- and record-level stand-in:
the SEM handshake, cumulative injection/repair shape, latency-14 stimulus,
output packing, TMR_STAT frame, UDP read-back path, and the ledger input format
are exercised; fault behaviour is synthetic and deterministic.  The runner is
the per-shot loop of campaigns/20261127-scd-a/task/run_scd_a.sh step 9, with
Vivado programming/read-back necessarily absent because no hardware exists.

    python host/tests/sim_scd_inject.py --targets <phase_a_targets.tsv> \
        --out <dir> --from 1 --to 200 [--ledger-out <dir>]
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
sys.path.insert(0, str(HOST))
sys.path.insert(0, str(HERE))
from cseu import proto as P  # noqa: E402
from cseu import stim as S  # noqa: E402
from cseu import udp as UDP  # noqa: E402
import inject_tmr  # noqa: E402
from sim_board import SimBoard, Clock, CALL_S, RUN_S  # noqa: E402

LAT = 14
USR = 0xC5E90009
DNA = 0x048752044E16854


def mask_of(map_bnd):
    if map_bnd in ("-", "", "?"):
        return 0
    return sum(1 << int(x) for x in map_bnd.split(","))


class SimScdBoard(SimBoard):
    """SimBoard with the Sc-D CSET personality and latency-14 output image."""

    behaviors = {}
    usr, dna = USR, DNA

    def __init__(self, port, baud=115200, timeout_s=10.0, log=None):
        super().__init__(port, baud, timeout_s, log)
        self.outbuf = bytearray()
        self.tmr = {"flags": 0, "dis_cycles": 0, "obs_cycles": 0}

    def _advance(self, dt):
        """SimBoard timing, with SEM injection as a bit flip rather than a set.
        A second injection of the same address therefore clears the fault."""
        Clock.t += dt
        if self.busy_until is not None and Clock.t >= self.busy_until:
            self.busy_until = None
            if self.pending is not None:
                self.fault = None if self.fault == self.pending else self.pending
            self.pending = None
            self.mode = "idle"
            self.tx += "SC 00\rI> "
            for cmd in self.queue:
                self.tx += self._exec(cmd)
            self.queue = []

    def ping(self):
        self._advance(CALL_S)
        return {"magic": "CSET", "version": 1, "iterations": 12, "out_width": 12, "latency": LAT,
                "usr_access": "%08x" % self.usr, "dna": "%015x" % self.dna, "dna_valid": True,
                "stim_aw": 16, "out_aw": 16, "baud_div": 868, "clk_mhz": 100}

    def _behaviour(self):
        if self.fault is None:
            return {"kind": "clean", "flags": 0}
        return self.behaviors.get(self.fault, {"kind": "N", "flags": 0})

    def run(self, start, count, out_base, m, drain):
        self._advance(RUN_S)
        codes, stamps, vals = [], [], []
        for slot in range(start, start + count):
            w = self.stim[slot]
            if not (w >> 12) & 1:
                continue
            codes.append(w & 0xFFF)
            vals.append(self.golden[w & 0xFFF])
        stamps = list(S.expected_stamps(self.stim, start, count, LAT))
        beh = self._behaviour()
        per_u = S.golden_u()
        bad = set()
        if beh["kind"] == "F":
            # Deterministic visible corruption at the phase-code level: mostly
            # one-LSB errors plus a few >32-LSB errors.  Only output behaviour
            # is simulated; this is not a hardware fault model.
            h = int(hashlib.sha256((self.fault or "0").encode()).hexdigest()[:8], 16)
            for j in range(12):
                c = (h + 97 * j) % 4096
                du = 1 if j < 9 else 40
                per_u[c] = (per_u[c] + du) & 0xFFF
                bad.add(c)
        mism = sum(1 for c in codes if c in bad)
        packed = S.pack_outputs(codes, stamps, per_u)
        n = len(codes)
        need = 4 * (out_base + n)
        if len(self.outbuf) < need:
            self.outbuf.extend(b"\x00" * (need - len(self.outbuf)))
        self.outbuf[4 * out_base:need] = packed
        self.tmr = {"flags": beh["flags"] if self.fault is not None else 0,
                    "dis_cycles": 0, "obs_cycles": n}
        words32 = list(struct.unpack("<%dI" % n, packed)) if n else []
        return {"n_in": n, "n_out": n, "mismatch": mism, "lat_err": 0, "underflow": 0,
                "ce_count": count, "clk_count": count * m, "crc": "%08x" % P.crc_out_words(words32),
                "out_words": n, "fifo_ovf": 0, "out_ovf": 0}

    def read_out_raw(self, base, count):
        self._advance(0.004)
        return bytes(self.outbuf[4 * base:4 * (base + count)])

    def tmr_stat(self):
        self._advance(CALL_S)
        return dict(self.tmr)


def fake_iface_addrs(iface):
    return b"\x02\x00\x00\x00\x00\x01", bytes([192, 0, 2, 1])


def fake_udp_read_out(board, base, count, tag, dst_mac, dst_ip, quiet_s=0.05, max_wait_s=10.0):
    return board.read_out_raw(base, count), {"base": base, "count": count, "tag": tag,
        "resends": 0, "resend_rounds": 0, "resend_s": 0.0, "rdout_fallback_words": 0,
        "simulated": 1, "pkts_expected": 0, "words_expected": count, "pkts_lost": 0}


def read_targets(path):
    lines = path.read_text(encoding="utf-8").splitlines()
    hdr = lines[0].split("\t")
    return [dict(zip(hdr, ln.split("\t"))) for ln in lines[1:] if ln.strip()]


def behaviour_for(row):
    # Deliberately simple deterministic coverage, not a failure-rate prediction.
    plane = row["plane"]
    h = int(hashlib.sha256(row["sem_n"].encode()).hexdigest()[:8], 16)
    q = h % 10
    if plane in ("tmr_a", "tmr_b", "tmr_c"):
        kind = "T" if q < 5 else ("N" if q < 9 else "F")
    elif plane == "tmr_vot":
        kind = "T" if q < 4 else ("N" if q < 7 else "F")
    else:
        kind = "T" if q < 2 else ("N" if q < 6 else "F")
    return {"kind": kind, "flags": mask_of(row["map_bnd"]) if kind == "T" else 0}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--targets", required=True, type=Path)
    ap.add_argument("--out", required=True, type=Path)
    ap.add_argument("--from", dest="lo", type=int, default=1)
    ap.add_argument("--to", dest="hi", type=int, default=200)
    ap.add_argument("--ledger-out", type=Path)
    a = ap.parse_args(argv)
    rows = [r for r in read_targets(a.targets) if a.lo <= int(r["idx"]) <= a.hi]
    if not rows:
        print("SIM_SCD FAIL no target rows")
        return 1
    a.out.mkdir(parents=True, exist_ok=True)
    exp = a.out / "exp"
    exp.mkdir(exist_ok=True)
    inject_tmr.Board = SimScdBoard
    inject_tmr.time = types.SimpleNamespace(monotonic=Clock.monotonic, sleep=Clock.sleep)
    UDP.iface_addrs = fake_iface_addrs
    UDP.udp_read_out = fake_udp_read_out
    counts = {"OK": 0, "U": 0}
    for row in rows:
        d = exp / row["shot"]
        if d.exists():
            print("SIM_SCD FAIL %s already exists" % d)
            return 1
        (d / "shots").mkdir(parents=True)
        grp = "%s|%s|%s" % (row["subclass"], row["stage"], row["map_bnd"])
        (d / "target.tsv").write_text("shot\tsem_n\tgroup\n%s\t%s\t%s\n" % (row["shot"], row["sem_n"], grp),
                                      encoding="utf-8")
        SimScdBoard.behaviors[row["sem_n"].upper()] = behaviour_for(row)
        args = ["--port", "SIM", "--expect-usr", "c5e90009", "--expect-dna", "048752044e16854",
                "--tmrd", "--latency", "14", "--golden-file", "model/golden/tmr12_expected.hex",
                "--expect-golden-sha256", "22208d0547259bbe50c6a962883fb4e859332f40b301100ed287ad093a6092d4",
                "--udp", "sim0", "--m", "1", "--targets", str(d / "target.tsv"), "--out", str(d)]
        rc = inject_tmr.main(args)
        counts["OK" if rc == 0 else "U"] += 1
        if rc not in (0, 1):
            print("SIM_SCD FAIL unexpected rc %d at %s" % (rc, row["shot"]))
            return 1
    print("SIM_SCD injections ok %d U %d" % (counts["OK"], counts["U"]))
    if a.ledger_out:
        sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "analysis" / "multifault"))
        import scd_phase_a_ledger as L
        a.ledger_out.mkdir(parents=True, exist_ok=True)
        rc = L.main(["scd_phase_a_ledger.py", "--targets", str(a.targets), "--exp", str(exp), "--from", str(a.lo), "--to", str(a.hi),
                     "--golden-raw-sha256", "161c0f4179dcf36394adca04fe9cef03f1a8aeca427741d2a25892eab432d773",
                     "--repo", str(Path(__file__).resolve().parents[2]), "--out", str(a.ledger_out)])
        print("SIM_SCD ledger rc=%d %s" % (rc, (a.ledger_out / "summary.txt").read_text().splitlines()[-1]
                                             if (a.ledger_out / "summary.txt").exists() else "no summary"))
        if rc:
            return 1
    print("SIM_SCD DONE ok shots %d" % len(rows))
    return 0


if __name__ == "__main__":
    sys.exit(main())

# -*- coding: utf-8 -*-
"""Unit tests for the TMR-D host additions (task 20261121-tmr-d1): proto.req_tmr_stat /
parse_tmr_stat, and the --tmrd gating of host/inject_tmr.py and host/health_check.py
(fake boards only; no hardware).  Also guards the byte-for-byte rule: with --tmrd off
nothing about the records or the PING expectation may change.

    python host/tests/test_tmrd.py            (stdlib unittest, no hardware)
"""
from __future__ import annotations

import struct
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace

HERE = Path(__file__).resolve().parent
HOST = HERE.parent
sys.path.insert(0, str(HOST))
from cseu import proto as P          # noqa: E402
from cseu import stim as S           # noqa: E402
import inject_tmr                    # noqa: E402
import health_check                  # noqa: E402

LAT = 28


class TestProto(unittest.TestCase):
    def test_req_tmr_stat_frame(self):
        self.assertEqual(P.req_tmr_stat(), b"\xA5\x17\x00\x00\x17")

    def test_parse_tmr_stat(self):
        p = struct.pack("<HII", 0x2005, 7, 29120)
        self.assertEqual(P.parse_tmr_stat(p),
                         {"flags": 0x2005, "dis_cycles": 7, "obs_cycles": 29120})

    def test_parse_tmr_stat_in_reply(self):
        # flags bit 6 set, dis=3, obs=29120 inside a full reply frame (5A | 0x97 | st16 | len16 | p | chk)
        payload = struct.pack("<HII", 0x0040, 3, 29120)
        body = bytes([0x97]) + b"\x00\x00" + len(payload).to_bytes(2, "little") + payload
        chk = 0
        for bb in body:
            chk ^= bb
        rep = P.parse_replies(b"\x5A" + body + bytes([chk]))[0]
        self.assertFalse(rep.nak)
        self.assertTrue(rep.chk_ok)
        self.assertEqual(P.parse_tmr_stat(rep.payload)["flags"], 0x40)


class _FakeRunBoard:
    """Minimal fake for inject_tmr.Seq.run_seq/health: correct outputs, clean summary."""
    def __init__(self, *a, **kw):
        self.tmr_calls = 0
        self.tmr = {"flags": 0, "dis_cycles": 0, "obs_cycles": 0}
        self._out = b""

    def run(self, start, count, out_base, m, drain):
        self._start, self._count = start, count
        codes = [w & 0xFFF for w in WORDS[start:start + count] if (w >> 12) & 1]
        stamps = [st & 0xFFFFF for st in S.expected_stamps(WORDS, start, count, LAT)]
        self._out = S.pack_outputs(codes, stamps, S.golden_u())
        n = len(codes)
        self.tmr["obs_cycles"] = n            # healthy fake: obs = this run's valids
        return {"n_in": n, "n_out": n, "mismatch": 0, "lat_err": 0, "underflow": 0,
                "ce_count": count, "clk_count": count * m, "crc": "00000000",
                "out_words": n, "fifo_ovf": 0, "out_ovf": 0}

    def read_out_raw(self, base, count):
        return self._out[: 4 * count]

    def tmr_stat(self):
        self.tmr_calls += 1
        return dict(self.tmr)

    def close(self):
        pass


WORDS, _WHERE = S.layout(lat=LAT)


def _seq(tmrd):
    a = SimpleNamespace(port="x", baud=0, udp="", m=1, seq="", tmrd=tmrd)
    return inject_tmr.Seq(a, log=lambda d: None)


class TestInjectTmrd(unittest.TestCase):
    def setUp(self):
        self._board = _FakeRunBoard()
        self._old = inject_tmr.Board
        inject_tmr.Board = lambda *a, **kw: self._board
        self._tmp = tempfile.TemporaryDirectory()
        (Path(self._tmp.name) / "shots").mkdir()

    def tearDown(self):
        inject_tmr.Board = self._old
        self._tmp.cleanup()

    def test_run_seq_no_tmrd_unchanged(self):
        sq = _seq(tmrd=False)
        _s, _raw, rd = sq.run_seq()
        self.assertNotIn("tmr_stat", rd)
        self.assertEqual(self._board.tmr_calls, 0)

    def test_run_seq_tmrd_reads_stat(self):
        sq = _seq(tmrd=True)
        _s, _raw, rd = sq.run_seq()
        self.assertEqual(self._board.tmr_calls, 1)
        self.assertEqual(rd["tmr_stat"]["obs_cycles"], sq.n_valid)

    def test_health_tmrd_clean_passes(self):
        sq = _seq(tmrd=True)
        rec = {}
        self.assertTrue(sq.health("pre", rec, Path(self._tmp.name)))
        self.assertEqual(rec["health"]["pre"]["read"]["tmr_stat"]["flags"], 0)

    def test_health_tmrd_flagged_fails(self):
        sq = _seq(tmrd=True)
        self._board.tmr["flags"] = 0x40
        rec = {}
        self.assertFalse(sq.health("pre", rec, Path(self._tmp.name)))


class _FakeHealthBoard(_FakeRunBoard):
    """Fake for health_check.one(): image-level outputs, SEM S report, tmr_stat."""
    def __init__(self, magic):
        super().__init__()
        self._magic = magic
        self._outs = bytearray()

    def ping(self):
        return {"magic": self._magic, "version": 1, "iterations": 13, "out_width": 12,
                "latency": LAT, "usr_access": "c5e3d001", "dna": "0" * 15, "clk_mhz": 100}

    def load_stim(self, words):
        self._words = list(words)

    def crc_stim(self, base, count):
        return P.crc_words16(self._words[base:base + count])

    def run(self, start, count, out_base, m, drain):
        codes = [w & 0xFFF for w in self._words[start:start + count] if (w >> 12) & 1]
        stamps = [st & 0xFFFFF for st in S.expected_stamps(self._words, start, count, LAT)]
        packed = S.pack_outputs(codes, stamps, S.golden_u())
        n = len(codes)
        while len(self._outs) < 4 * (out_base + n):
            self._outs += b"\x00" * 4
        self._outs[4 * out_base:4 * (out_base + n)] = packed
        self.tmr["obs_cycles"] = n
        words32 = list(struct.unpack("<%dI" % n, packed))
        return {"n_in": n, "n_out": n, "mismatch": 0, "lat_err": 0, "underflow": 0,
                "ce_count": count, "clk_count": count * m, "crc": "%08x" % P.crc_out_words(words32),
                "out_words": n, "fifo_ovf": 0, "out_ovf": 0}

    def read_out_raw(self, base, count):
        return bytes(self._outs[4 * base:4 * (base + count)])

    def sem(self, cmd, ms):
        return SimpleNamespace(payload=b"S>\r\n", status=lambda: {
            "sem_idle": True, "heartbeat": True, "initialization": False, "observation": True,
            "correction": False, "classification": False, "injection": False,
            "essential": False, "uncorrectable": False, "fifo_ovf": False})


class TestHealthTmrd(unittest.TestCase):
    def test_tmrd_pass(self):
        b = _FakeHealthBoard("CSET")
        rec = {}
        fails = health_check.one(b, WORDS, _WHERE, rec, lat=LAT, tmrd=True)
        self.assertEqual(fails, [])
        n_all = sum(1 for w in WORDS if (w >> 12) & 1)
        self.assertEqual(rec["tmr_stat_m1"]["obs_cycles"], n_all)
        self.assertIn("tmr_stat_m3", rec)

    def test_tmrd_bad_magic_fails(self):
        b = _FakeHealthBoard("CSEU")
        fails = health_check.one(b, WORDS, _WHERE, {}, lat=LAT, tmrd=True)
        self.assertTrue(any("ping" in f for f in fails))

    def test_tmrd_flagged_fails(self):
        b = _FakeHealthBoard("CSET")
        b.tmr["flags"] = 1
        fails = health_check.one(b, WORDS, _WHERE, {}, lat=LAT, tmrd=True)
        self.assertTrue(any("tmr_stat" in f for f in fails))

    def test_no_tmrd_skips_stat(self):
        b = _FakeHealthBoard("CSEU")
        rec = {}
        fails = health_check.one(b, WORDS, _WHERE, rec, lat=LAT, tmrd=False)
        self.assertEqual(fails, [])
        self.assertNotIn("tmr_stat_m1", rec)
        self.assertEqual(b.tmr_calls, 0)


if __name__ == "__main__":
    unittest.main()

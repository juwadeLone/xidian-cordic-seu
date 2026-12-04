# -*- coding: utf-8 -*-
"""Board driver: one request, one reply, over the UART (pyserial).  Protocol in host/cseu/proto.py.

The board answers every request (including NAKs) and accepts the next request only after its reply
is out, so this driver never pipelines.  Every exchange can be logged (request bytes, reply bytes,
host time) for the shot records.
"""
from __future__ import annotations

import time
from typing import Callable, List, Optional

from . import proto as P


class BoardError(RuntimeError):
    pass


class Board:
    def __init__(self, port: str, baud: int = 115200, timeout_s: float = 10.0,
                 log: Optional[Callable[[dict], None]] = None):
        import serial  # pyserial; imported here so proto/stim work without it
        self.ser = serial.Serial(port, baud, timeout=0.05)
        self.timeout_s = timeout_s
        self.log = log
        self.ser.reset_input_buffer()

    def close(self) -> None:
        self.ser.close()

    def _read_exact(self, n: int, deadline: float) -> bytes:
        buf = bytearray()
        while len(buf) < n:
            if time.monotonic() > deadline:
                raise BoardError("reply timeout (%d of %d bytes)" % (len(buf), n))
            buf += self.ser.read(n - len(buf))
        return bytes(buf)

    def xfer(self, req: bytes, timeout_s: Optional[float] = None) -> P.Reply:
        t0 = time.monotonic()
        deadline = t0 + (timeout_s or self.timeout_s)
        self.ser.write(req)
        self.ser.flush()
        # resynchronise on the reply marker; stray bytes are an error worth recording
        stray = bytearray()
        while True:
            b = self._read_exact(1, deadline)
            if b == b"\x5A":
                break
            stray += b
        hdr = self._read_exact(5, deadline)
        ln = hdr[3] | hdr[4] << 8
        rest = self._read_exact(ln + 1, deadline)
        raw = b"\x5A" + hdr + rest
        rep = P.parse_replies(raw)[0]
        if self.log:
            self.log({"t": t0, "dt": time.monotonic() - t0, "req_cmd": req[1], "req_len": len(req),
                      "reply_cmd": rep.rcmd, "st": rep.st, "reply_len": ln, "stray": stray.hex(),
                      "chk_ok": rep.chk_ok})
        if not rep.chk_ok:
            raise BoardError("reply checksum error for command 0x%02x" % req[1])
        return rep

    def call(self, req: bytes, timeout_s: Optional[float] = None) -> P.Reply:
        rep = self.xfer(req, timeout_s)
        if rep.nak:
            raise BoardError("NAK for command 0x%02x: %s" % rep.nak)
        return rep

    # ---- commands ----
    def ping(self) -> dict:
        return P.parse_ping(self.call(P.req_ping()).payload)

    def load_stim(self, words: List[int], base: int = 0) -> None:
        for a in range(0, len(words), P.WR_CHUNK):
            chunk = words[a:a + P.WR_CHUNK]
            n = int.from_bytes(self.call(P.req_wr_stim(base + a, chunk), 30.0).payload, "little")
            if n != len(chunk):
                raise BoardError("WR_STIM wrote %d of %d words at %d" % (n, len(chunk), base + a))

    def crc_stim(self, base: int, count: int) -> int:
        p = self.call(P.req_crc_stim(base, count)).payload
        return int.from_bytes(p[:4], "little")

    def run(self, start: int, count: int, out_base: int, m: int, drain: int) -> dict:
        return P.parse_summary(self.call(P.req_run(start, count, out_base, m, drain)).payload)

    def read_out_raw(self, base: int, count: int) -> bytes:
        out = bytearray()
        for a in range(0, count, P.RD_OUT_MAX):
            n = min(P.RD_OUT_MAX, count - a)
            out += self.call(P.req_rd_out(base + a, n), 60.0).payload
        return bytes(out)

    def sem(self, cmd: str, timeout_ms: int = 2000) -> P.Reply:
        return self.call(P.req_sem(cmd, timeout_ms), timeout_ms / 1000.0 + 5.0)

    def sem_read(self) -> P.Reply:
        return self.call(P.req_sem_read())

    def status(self) -> P.Reply:
        return self.call(P.req_status())

    def tmr_stat(self) -> dict:
        return P.parse_tmr_stat(self.call(P.req_tmr_stat()).payload)

    # ---- UDP read-back (task 20261109-lab-udp1) ----
    def net_cfg(self, dst_mac: bytes, dst_ip: bytes) -> P.Reply:
        return self.call(P.req_net_cfg(dst_mac, dst_ip))

    def udp_out(self, base: int, count: int, tag: int) -> dict:
        # the reply only comes after every datagram has been sent (~10 ms worst case)
        return P.parse_udp_out(self.call(P.req_udp_out(base, count, tag), 30.0).payload)

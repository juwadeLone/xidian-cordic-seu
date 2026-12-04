# -*- coding: utf-8 -*-
"""Host side of the harness UART protocol (rtl/harness/cseu_cmd.sv).  Standard library only.

    request  A5 | cmd | len16 | payload | chk     chk = XOR(cmd, len bytes, payload)
    reply    5A | rcmd | st16 | len16 | payload | chk     chk = XOR(rcmd .. payload)

Used both by the board driver (host/cseu/board.py, pyserial) and by the simulation check
(sim/harness_check.py), so the bytes the testbench sends are the bytes the lab host sends.
"""
from __future__ import annotations

import struct
import zlib
from dataclasses import dataclass
from typing import Dict, Iterable, List, Optional, Tuple

PING, WR_STIM, RD_STIM, CRC_STIM, RUN, RD_OUT, SUMMARY = 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07
SEM_CMD, SEM_READ, STATUS = 0x10, 0x11, 0x12
TMR_STAT = 0x17
NET_CFG, UDP_OUT = 0x08, 0x09
NAK = 0xFF
NAK_REASONS = {1: "checksum", 2: "unknown command", 3: "payload too long", 4: "bad length", 5: "run busy"}
ST_BITS = ("initialization", "observation", "correction", "classification", "injection", "essential",
           "uncorrectable", "sem_idle", "heartbeat_seen", "run_busy", "sem_fifo_ovf", "rx_dropped",
           "sem_timeout", "dna_valid")
WR_CHUNK = 1024          # words per WR_STIM request
RD_OUT_MAX = 16383       # words per RD_OUT request (payload length is 16 bits)
RD_STIM_MAX = 32767


def frame(cmd: int, payload: bytes = b"") -> bytes:
    if len(payload) > 0xFFFF:
        raise ValueError("payload too long")
    hdr = bytes([cmd, len(payload) & 0xFF, len(payload) >> 8])
    c = 0
    for b in hdr + payload:
        c ^= b
    return b"\xA5" + hdr + payload + bytes([c])


def req_ping() -> bytes:
    return frame(PING)


def req_wr_stim(addr: int, words: Iterable[int]) -> bytes:
    w = list(words)
    return frame(WR_STIM, struct.pack("<H", addr) + struct.pack("<%dH" % len(w), *w))


def req_rd_stim(addr: int, count: int) -> bytes:
    if not 0 <= count <= RD_STIM_MAX:
        raise ValueError("RD_STIM count %d out of range" % count)
    return frame(RD_STIM, struct.pack("<HH", addr, count))


def req_crc_stim(addr: int, count: int) -> bytes:
    return frame(CRC_STIM, struct.pack("<HH", addr, count))


def req_run(start: int, count: int, out_base: int, m: int, drain: int) -> bytes:
    return frame(RUN, struct.pack("<HHHBH", start, count, out_base, m, drain))


def req_rd_out(addr: int, count: int) -> bytes:
    return frame(RD_OUT, struct.pack("<HH", addr, count))


def req_summary() -> bytes:
    return frame(SUMMARY)


def req_sem(ascii_cmd: str, timeout_ms: int = 2000) -> bytes:
    # the board multiplies timeout_ms by CLK_HZ/1000 in 32 bits: keep it below 2^32 / 100000
    if not 0 <= timeout_ms <= 42949:
        raise ValueError("SEM timeout %d ms out of range" % timeout_ms)
    b = ascii_cmd.encode("ascii")
    if not b.endswith(b"\r"):
        b += b"\r"
    if len(b) > 32:
        raise ValueError("SEM command longer than 32 bytes")
    return frame(SEM_CMD, struct.pack("<H", timeout_ms) + b)


def req_sem_read() -> bytes:
    return frame(SEM_READ)


def req_status() -> bytes:
    return frame(STATUS)


def req_tmr_stat() -> bytes:
    return frame(TMR_STAT)


def req_net_cfg(dst_mac: bytes, dst_ip: bytes) -> bytes:
    """NET_CFG: dst_mac 6 B + dst_ip 4 B, both in wire/network byte order."""
    if len(dst_mac) != 6 or len(dst_ip) != 4:
        raise ValueError("NET_CFG needs 6 MAC + 4 IP bytes")
    return frame(NET_CFG, dst_mac + dst_ip)


def req_udp_out(base: int, count: int, tag: int) -> bytes:
    """UDP_OUT: base16, count16 (words), tag16.  Reply: pkts16, words32, status16.

    Only field widths are checked here; count == 0 or base + count > 65536 is a
    valid request that the board answers with NAK 4 (bad length), which tests and
    diagnostics rely on."""
    if not (0 <= base <= 0xFFFF and 0 <= count <= 0xFFFF):
        raise ValueError("UDP_OUT fields %d/%d out of range" % (base, count))
    if not 0 <= tag <= 0xFFFF:
        raise ValueError("UDP_OUT tag %d out of range" % tag)
    return frame(UDP_OUT, struct.pack("<HHH", base, count, tag))


def parse_udp_out(p: bytes) -> Dict[str, int]:
    pkts, words, status = struct.unpack("<HIH", p)
    return {"pkts": pkts, "words": words, "status": status}


@dataclass
class Reply:
    rcmd: int
    st: int
    payload: bytes
    chk_ok: bool

    @property
    def cmd(self) -> int:
        return self.rcmd & 0x7F

    @property
    def nak(self) -> Optional[Tuple[int, str]]:
        if self.rcmd != NAK:
            return None
        return self.payload[0], NAK_REASONS.get(self.payload[1], "reason %d" % self.payload[1])

    def status(self) -> Dict[str, bool]:
        return {n: bool((self.st >> i) & 1) for i, n in enumerate(ST_BITS)}


def parse_replies(data: bytes) -> List[Reply]:
    """Split a byte stream into replies; raises on bytes outside a reply."""
    out, i = [], 0
    while i < len(data):
        if data[i] != 0x5A:
            raise ValueError("stray byte 0x%02x at %d" % (data[i], i))
        if i + 7 > len(data):
            raise ValueError("truncated reply header at %d" % i)
        rcmd, st, ln = data[i + 1], data[i + 2] | data[i + 3] << 8, data[i + 4] | data[i + 5] << 8
        end = i + 6 + ln
        if end + 1 > len(data):
            raise ValueError("truncated reply at %d (len %d)" % (i, ln))
        c = 0
        for b in data[i + 1:end]:
            c ^= b
        out.append(Reply(rcmd, st, bytes(data[i + 6:end]), c == data[end]))
        i = end + 1
    return out


def parse_ping(p: bytes) -> Dict:
    magic, ver, it, ow, lat, usr, d_lo, d_hi, dv, saw, oaw, bdiv, mhz = struct.unpack("<4sBBBBIIIBBBHB", p)
    return {"magic": magic.decode("ascii", "replace"), "version": ver, "iterations": it, "out_width": ow,
            "latency": lat, "usr_access": "%08x" % usr, "dna": "%015x" % ((d_hi << 32) | d_lo),
            "dna_valid": bool(dv), "stim_aw": saw, "out_aw": oaw, "baud_div": bdiv, "clk_mhz": mhz}


SUMMARY_FIELDS = ("n_in", "n_out", "mismatch", "lat_err", "underflow", "ce_count", "clk_count", "crc", "out_words")


def parse_summary(p: bytes) -> Dict:
    v = struct.unpack("<9IB", p)
    d = dict(zip(SUMMARY_FIELDS, v[:9]))
    d["crc"] = "%08x" % d["crc"]
    d["fifo_ovf"], d["out_ovf"] = bool(v[9] & 1), bool(v[9] & 2)
    return d


def parse_tmr_stat(p: bytes) -> Dict[str, int]:
    flags, dis, obs = struct.unpack("<HII", p)
    return {"flags": flags, "dis_cycles": dis, "obs_cycles": obs}


def parse_out_words(p: bytes) -> List[Tuple[int, int]]:
    """[(stamp, sin)] from RD_OUT payload: word = stamp[31:12] | sin[11:0] (two's complement)."""
    res = []
    for (w,) in struct.iter_unpack("<I", p):
        s = w & 0xFFF
        res.append((w >> 12, s - 0x1000 if s & 0x800 else s))
    return res


def crc_words16(words: Iterable[int]) -> int:
    return zlib.crc32(b"".join(struct.pack("<H", w) for w in words)) & 0xFFFFFFFF


def crc_out_words(raw_words: Iterable[int]) -> int:
    return zlib.crc32(b"".join(struct.pack("<I", w) for w in raw_words)) & 0xFFFFFFFF

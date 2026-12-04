# -*- coding: utf-8 -*-
"""UDP read-back client (task 20261109-lab-udp1 §1.5).

After NET_CFG + UDP_OUT the board streams the output buffer as UDP datagrams to
<host-ip>:8080.  Each datagram payload is

    "CSEU" | tag u16 | seq u16 | base u32 | nwords u16 | flags u16 | data nwords*4

little-endian; flags bit0 marks the last datagram of that UDP_OUT.  `data` is the
output word bytes in exactly the RD_OUT order.

udp_read_out() issues one UDP_OUT for [base, base+count), collects datagrams,
finds missing word ranges, resends each range with a fresh UDP_OUT (at most 3
resend rounds per range), and finally tops up whatever is still missing with
RD_OUT.  It returns the reassembled bytes and statistics (packet loss, resends,
retries, RD_OUT fallback, timings) for the result record.
"""
from __future__ import annotations

import socket
import struct
import time
from typing import Dict, List, Optional, Tuple

UDP_PORT = 8080
PKT_WORDS = 256            # words per full datagram (16 B header + 1024 B data = 1040 B)
HDR_LEN = 16
RESEND_ROUNDS = 3


def iface_mac(iface: str) -> bytes:
    with open("/sys/class/net/%s/address" % iface, "r", encoding="ascii") as f:
        return bytes.fromhex(f.read().strip().replace(":", ""))


def iface_ipv4(iface: str) -> bytes:
    """IPv4 address of iface as 4 bytes in network order (no external tools)."""
    import fcntl
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        # struct ifreq is 40 bytes: ifr_name[16] | sockaddr_in | padding.
        # sin_addr sits at offset 20 (family u16 + port u16 ahead of it).
        ifr = struct.pack("16sH2s4s8s8x", iface.encode()[:15], socket.AF_INET,
                          b"\x00\x00", b"\x00" * 4, b"\x00" * 8)
        res = fcntl.ioctl(s, 0x8915, ifr)          # SIOCGIFADDR
        return res[20:24]
    finally:
        s.close()


def iface_addrs(iface: str) -> Tuple[bytes, bytes]:
    return iface_mac(iface), iface_ipv4(iface)


def _open_socket() -> socket.socket:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4 * 1024 * 1024)
    s.bind(("", UDP_PORT))
    s.settimeout(0.05)
    return s


def _parse_datagram(payload: bytes) -> Optional[Tuple[int, int, int, int, int, bytes]]:
    """-> (tag, seq, base, nwords, flags, data) or None if not one of ours."""
    if len(payload) < HDR_LEN + 4 or payload[:4] != b"CSEU":
        return None
    tag, seq, base, nwords, flags = struct.unpack_from("<HHIHH", payload, 4)
    if len(payload) != HDR_LEN + nwords * 4:
        return None
    return tag, seq, base, nwords, flags, payload[HDR_LEN:]


class _Collector:
    """Reassembly state for one udp_read_out() call."""

    def __init__(self, base: int, count: int):
        self.base = base
        self.count = count
        self.buf = bytearray(count * 4)
        self.have = bytearray(count)               # per-word flags
        self.pkts_rx = 0
        self.pkts_dup = 0                          # datagrams whose words were all known
        self.words_filled = 0
        self.stray = 0                             # datagrams of other tags / malformed
        self.seen: Dict[int, set] = {}             # tag -> seqs received
        self.expected: Dict[int, int] = {}         # tag -> expected packet count

    def feed(self, payload: bytes, tags: set) -> None:
        p = _parse_datagram(payload)
        if p is None:
            self.stray += 1
            return
        tag, seq, pbase, nwords, flags, data = p
        if tag not in tags:
            self.stray += 1
            return
        self.pkts_rx += 1
        self.seen.setdefault(tag, set()).add(seq)
        new = 0
        for i in range(nwords):
            w = pbase + i - self.base
            if 0 <= w < self.count and not self.have[w]:
                self.buf[w * 4:(w + 1) * 4] = data[i * 4:(i + 1) * 4]
                self.have[w] = 1
                new += 1
        if new == 0:
            self.pkts_dup += 1
        self.words_filled += new

    def missing_ranges(self) -> List[Tuple[int, int]]:
        """Contiguous [first, last] word-index ranges still missing."""
        out, i = [], 0
        while i < self.count:
            if self.have[i]:
                i += 1
                continue
            j = i
            while j + 1 < self.count and not self.have[j + 1]:
                j += 1
            out.append((i, j))
            i = j + 1
        return out

    def pkts_lost(self, tag: int) -> int:
        exp = self.expected.get(tag, 0)
        return max(0, exp - len(self.seen.get(tag, set())))


def _drain(sock: socket.socket, col: _Collector, tags: set,
           deadline: float, quiet_s: float) -> Dict[str, float]:
    """Receive until `deadline` or `quiet_s` without a datagram; returns timings."""
    t0 = time.monotonic()
    last_pkt = t0
    n = 0
    while True:
        now = time.monotonic()
        if now >= deadline or (n and now - last_pkt > quiet_s):
            break
        try:
            data, _addr = sock.recvfrom(4096)
        except socket.timeout:
            continue
        except OSError:
            break
        n += 1
        last_pkt = time.monotonic()
        col.feed(data, tags)
    return {"collect_s": time.monotonic() - t0, "pkts_seen_on_wire": n}


def udp_read_out(board, base: int, count: int, tag: int,
                 dst_mac: bytes, dst_ip: bytes,
                 quiet_s: float = 0.05, max_wait_s: float = 10.0) -> Tuple[bytes, dict]:
    """Read output words [base, base+count) over UDP; returns (bytes, stats).

    board   : cseu.board.Board (UART command channel)
    tag     : caller-chosen tag for the primary UDP_OUT (resends get fresh tags)
    """
    stats: Dict[str, object] = {"base": base, "count": count, "tag": tag,
                                "resends": 0, "resend_rounds": 0, "resend_s": 0.0,
                                "rdout_fallback_words": 0}
    t_start = time.monotonic()
    col = _Collector(base, count)
    sock = _open_socket()
    tags: set = set()
    try:
        board.net_cfg(dst_mac, dst_ip)
        t0 = time.monotonic()
        rep = board.udp_out(base, count, tag)
        stats["udp_out_call_s"] = time.monotonic() - t0
        stats["pkts_expected"] = rep["pkts"]
        stats["words_expected"] = rep["words"]
        stats["udp_status"] = rep["status"]
        col.expected[tag] = rep["pkts"]
        tags.add(tag)

        # primary collection: all packets should arrive within a few ms; give the
        # socket a generous window but stop early on a quiet period
        stats["wire_primary"] = _drain(sock, col, tags, t0 + max_wait_s, quiet_s)
        stats["primary_missing_words"] = count - col.words_filled

        # resend rounds for still-missing ranges
        for rnd in range(1, RESEND_ROUNDS + 1):
            ranges = col.missing_ranges()
            if not ranges:
                break
            stats["resend_rounds"] = rnd
            for ws, we in ranges:
                rbase, rcnt = base + ws, we - ws + 1
                rtag = (tag + rnd * 0x100 + ws) & 0xFFFF
                while rtag in tags:
                    rtag = (rtag + 1) & 0xFFFF
                t1 = time.monotonic()
                rrep = board.udp_out(rbase, rcnt, rtag)
                stats["resends"] = int(stats["resends"]) + 1
                col.expected[rtag] = rrep["pkts"]
                tags.add(rtag)
                stats.setdefault("wire_resends", []).append(
                    _drain(sock, col, tags, t1 + max_wait_s, quiet_s))
                stats["resend_s"] = float(stats["resend_s"]) + (time.monotonic() - t1)

        # RD_OUT fallback for whatever is still missing
        for ws, we in col.missing_ranges():
            rbase, rcnt = base + ws, we - ws + 1
            raw = board.read_out_raw(rbase, rcnt)
            col.buf[ws * 4:(we + 1) * 4] = raw
            for w in range(ws, we + 1):
                col.have[w] = 1
            stats["rdout_fallback_words"] = int(stats["rdout_fallback_words"]) + rcnt

        stats.update({
            "pkts_rx": col.pkts_rx,
            "pkts_dup": col.pkts_dup,
            "pkts_lost": sum(col.pkts_lost(t) for t in col.expected),
            "stray_datagrams": col.stray,
            "words_via_udp": col.words_filled,
            "words_still_missing": sum(1 for w in col.have if not w),
            "total_s": time.monotonic() - t_start,
        })
        return bytes(col.buf), stats
    finally:
        sock.close()

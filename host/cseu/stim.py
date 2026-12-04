# -*- coding: utf-8 -*-
"""Frozen stimulus image for the harness (plan V2 §3.6, frozen spec D008 §3).

The stimulus RAM holds the sequence set S, each sequence preceded by its own preamble of
LATENCY + 4 zero phases.  A run plays one contiguous slot range; `layout()` gives each sequence's
slot range so the host can run them one by one or all at once, and the slow-mode run replays the
ascending sequence with m = 3.  Words: bit 12 = valid, bits 11:0 = phase.
Expected outputs come from the bit-exact model (model/cordic), never from the board.
"""
from __future__ import annotations

import os
import random
import sys
from pathlib import Path
from typing import Dict, List, Tuple

ROOT = Path(__file__).resolve().parents[2]
N = 4096
LATENCY = 15
PREAMBLE = LATENCY + 4
SEEDS = (20261109, 20261110)
CONST_STEP, CONST_REPEAT = 64, 3
SLOW_M = 3


def _bitrev(c: int) -> int:
    return int(format(c, "012b")[::-1], 2)


def sequences() -> Dict[str, List[Tuple[int, int]]]:
    """name -> [(valid, phase)] without preamble (same set as sim/gen_dut_vectors.py)."""
    s = {"ascending": [(1, c) for c in range(N)],
         "descending": [(1, c) for c in reversed(range(N))],
         "bitreversed": [(1, _bitrev(c)) for c in range(N)]}
    for seed in SEEDS:
        perm = list(range(N))
        random.Random(seed).shuffle(perm)
        s["perm_%d" % seed] = [(1, c) for c in perm]
    s["constant_blocks"] = [(1, c) for c in range(0, N, CONST_STEP) for _ in range(CONST_REPEAT)]
    s["alternating"] = [(1, c ^ x) for c in range(N // 2) for x in (0, N // 2)]
    bub = []
    for c in range(N):
        bub.append((1, c))
        if c % 7 == 3:
            bub += [(0, (c * 37) & (N - 1))] * (1 + c % 3)
    s["ascending_bubbles"] = bub
    return s


def layout(lat: int = LATENCY) -> Tuple[List[int], Dict[str, Tuple[int, int]]]:
    """(stimulus words, name -> (start slot, slot count incl. preamble)).  Preamble = lat + 4."""
    words, where = [], {}
    for name, seq in sequences().items():
        start = len(words)
        words += [(1 << 12) | 0] * (lat + 4)
        words += [(v << 12) | c for v, c in seq]
        where[name] = (start, len(words) - start)
    return words, where


def golden() -> List[int]:
    gf = os.environ.get("CSEU_GOLDEN_FILE", "model/golden/c1_expected.hex")
    txt = (ROOT / gf).read_text(encoding="ascii").split()
    return [int(t, 16) - 0x1000 if int(t, 16) & 0x800 else int(t, 16) for t in txt]


def expected_outputs(words: List[int], start: int, count: int) -> List[int]:
    """Model outputs for the valid slots of a run, in order (in-order pairing, static DUT)."""
    g = golden()
    return [g[w & 0xFFF] for w in words[start:start + count] if (w >> 12) & 1]


def expected_stamps(words: List[int], start: int, count: int, lat: int = LATENCY) -> List[int]:
    """Stamp (ce clocks since run start, counted after the clock) of each expected output."""
    return [k + 1 + lat for k, w in enumerate(words[start:start + count]) if (w >> 12) & 1]


# ---- output RAM of one shot (D033): the m = 1 run over the whole image at base 0, then the m = 3 run
# over the ascending sequence right after it.  Output i belongs to the phase code of the i-th valid
# input slot of its run (in-order pairing), preamble slots included; word = stamp[31:12] | value[11:0].

def out_layout(lat: int = LATENCY) -> Tuple[List[int], List[int]]:
    """(codes, stamps) of every output word of a shot's output RAM, in RAM order."""
    words, where = layout(lat=lat)
    a0, c0 = where["ascending"]
    codes = ([w & 0xFFF for w in words if (w >> 12) & 1]
             + [w & 0xFFF for w in words[a0:a0 + c0] if (w >> 12) & 1])
    stamps = [st & 0xFFFFF for st in expected_stamps(words, 0, len(words), lat)
              + expected_stamps(words, a0, c0, lat)]
    return codes, stamps


def golden_u() -> List[int]:
    """Golden output of every phase code as a 12-bit field (two's complement, 0..4095)."""
    return [v & 0xFFF for v in golden()]


def pack_outputs(codes: List[int], stamps: List[int], per_code_u: List[int]) -> bytes:
    """Output RAM bytes for one 12-bit value per phase code and the expected stamps."""
    import struct
    return struct.pack("<%dI" % len(codes), *[(st << 12) | per_code_u[c] for st, c in zip(stamps, codes)])


def code_diff(raw: bytes, codes: List[int], stamps: List[int], gold_u: List[int]):
    """[[code, value_u], ...] for the codes whose value differs from the golden one, if raw is exactly
    the expected stamps with one value per code; otherwise None (dynamic or protocol fault)."""
    import struct
    if len(raw) != 4 * len(codes):
        return None
    per = {}
    for w, st, c in zip(struct.unpack("<%dI" % len(codes), raw), stamps, codes):
        if (w >> 12) != st:
            return None
        v = w & 0xFFF
        if per.setdefault(c, v) != v:
            return None
    vals = list(gold_u)
    diff = sorted([c, v] for c, v in per.items() if v != gold_u[c])
    for c, v in diff:
        vals[c] = v
    return diff if pack_outputs(codes, stamps, vals) == raw else None


def apply_code_diff(diff, codes: List[int], stamps: List[int], gold_u: List[int]) -> bytes:
    """Output RAM bytes rebuilt from a code_diff record."""
    vals = list(gold_u)
    for c, v in diff:
        vals[int(c)] = int(v)
    return pack_outputs(codes, stamps, vals)


def word_diff(raw: bytes, ref: bytes):
    """[(index, word), ...] of the 32-bit words where raw differs from ref (same length), else None."""
    import struct
    if len(raw) != len(ref) or len(raw) % 4:
        return None
    n = len(raw) // 4
    return [(i, w) for i, (w, g) in enumerate(zip(struct.unpack("<%dI" % n, raw), struct.unpack("<%dI" % n, ref)))
            if w != g]


def apply_word_diff(pairs, ref: bytes) -> bytes:
    import struct
    words = list(struct.unpack("<%dI" % (len(ref) // 4), ref))
    for i, w in pairs:
        words[int(i)] = int(w)
    return struct.pack("<%dI" % len(words), *words)


# ---- new input sequences (FREEZE_v1 §6 E5, D041).  Not part of S: everything above is unchanged, so the
# dev records still rebuild with layout() / out_layout().  The E5 image is S's image, unchanged, followed
# by the four sequences in the frozen order, each with its own preamble.  A shot plays them as a separate
# third run at m = 1 after S's two runs; its outputs go after the 33,131 words of S's two runs, so S's
# output positions and stamps are the same as in the dev campaign.

E5_ORDER = ("perm_20261111", "perm_20261112", "step_1229", "quad_3_4")
E5_SEEDS = (20261111, 20261112)
E5_STEP = 1229


def e5_sequences() -> Dict[str, List[Tuple[int, int]]]:
    """name -> [(valid, phase)] without preamble, in the frozen order (FREEZE_v1.json new_sequences)."""
    s = {}
    for seed in E5_SEEDS:
        perm = list(range(N))
        random.Random(seed).shuffle(perm)
        s["perm_%d" % seed] = [(1, c) for c in perm]
    s["step_%d" % E5_STEP] = [(1, (E5_STEP * k) % N) for k in range(N)]
    s["quad_3_4"] = [(1, (3 * k + 4 * k * k) % N) for k in range(N)]
    return {name: s[name] for name in E5_ORDER}


def layout_e5(lat: int = LATENCY) -> Tuple[List[int], Dict[str, Tuple[int, int]], Tuple[int, int]]:
    """(stimulus words, name -> (start slot, slot count incl. preamble), (start, count) of the third run).
    words[:len(layout(lat=lat)[0])] is S's image exactly."""
    words, where = layout(lat=lat)
    start = len(words)
    for name, seq in e5_sequences().items():
        s0 = len(words)
        words += [(1 << 12) | 0] * (lat + 4)
        words += [(v << 12) | c for v, c in seq]
        where[name] = (s0, len(words) - s0)
    return words, where, (start, len(words) - start)


def out_layout_e5(lat: int = LATENCY) -> Tuple[List[int], List[int], int]:
    """(codes, stamps, base) of the third run's output words: output i belongs to the phase code of the
    i-th valid slot of the third run (preambles included); stamps count from the third run's start;
    base = first output word, right after the two runs of S (len(out_layout(lat=lat)[0]))."""
    words, _where, (st, cnt) = layout_e5(lat=lat)
    codes = [w & 0xFFF for w in words[st:st + cnt] if (w >> 12) & 1]
    stamps = [x & 0xFFFFF for x in expected_stamps(words, st, cnt, lat)]
    return codes, stamps, len(out_layout(lat=lat)[0])


def image_sha256(words: List[int]) -> str:
    """SHA-256 of a stimulus image hashed as one "%04x\\n" line per word (as inject.py / health_check.py)."""
    import hashlib
    return hashlib.sha256("".join("%04x\n" % w for w in words).encode("ascii")).hexdigest()

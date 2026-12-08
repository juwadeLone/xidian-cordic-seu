#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Generate multi-mode board vector ROM, stimulus images, and reference tables (100% full-domain coverage).

Encoding (sentinel bubble, zero UART/UDP protocol changes, supports up to 65,535 vectors):
  - stim_mem 16-bit word == 0xFFFF : bubble (slot_valid = 0)
  - stim_mem 16-bit word != 0xFFFF : valid  (slot_valid = 1, vec_idx = word[ROM_AW-1:0])

ROM sizing & coverage (valid-domain vectors ONLY; OOR reserved for RTL/G1):
  - CR (4,096), CV (24,576), LV (24,316), HR (4,096), HV (21,036):
      ROM_AW=15, ROM_DEPTH=32,768 (32 BRAM36).
      8 segments = 28,864 valid payload + 8*(lat+4) preambles + 1,170 CR-cadence bubbles:
        lat14: 29,008 valid / 30,178 slots; lat15: 29,016 valid / 30,186 slots.
      100% of all valid-domain vectors covered.
  - LR (49,152):
      ROM_AW=16, ROM_DEPTH=49,152 (48 BRAM36).
      8 segments = 49,152 valid payload (seg0..seg6 ascending 0..45055 + seg7_gapped 45056..49151
      with 1,170 CR-cadence bubbles) + 8*(lat+4) preambles:
        lat14: 49,296 valid / 50,466 slots; lat15: 49,304 valid / 50,474 slots (< 65,536).
      100% of all 49,152 valid LR vectors covered in a single board run!
"""
from __future__ import annotations

import argparse
import hashlib
import json
import random
import struct
import sys
from pathlib import Path

BOARD_ROOT = Path(__file__).resolve().parents[1]
DEFAULT_VEC_DIR = BOARD_ROOT.parent / "model" / "vectors"
DEFAULT_OUT_ROOT = Path(__file__).resolve().parent

DUAL_OUT = {"CV", "HR", "HV"}
STD_PAYLOAD_VALID = 28864
BUBBLE_SENTINEL = 0xFFFF
TAIL = 8192
SEEDS = (20261109, 20261110)


def s12(u: int) -> int:
    u &= 0xFFF
    return u - 0x1000 if (u & 0x800) else u


def load_mode_vectors(mode: str, vec_dir: Path):
    vf = vec_dir / f"{mode}_vectors.txt"
    vecs = []
    for ln in vf.read_text(encoding="ascii").splitlines():
        t = ln.split()
        if not t:
            continue
        x, y, z = int(t[0], 16) & 0xFFF, int(t[1], 16) & 0xFFF, int(t[2], 16) & 0xFFF
        vecs.append((x, y, z))

    refs = {}
    dual = mode in DUAL_OUT
    for k in (10, 11, 12, 13):
        rf = vec_dir / f"{mode}_ref_{k}.hex"
        arr = []
        for ln in rf.read_text(encoding="ascii").splitlines():
            t = ln.split()
            if not t:
                continue
            q0 = int(t[0], 16) & 0xFFF
            q1 = (int(t[1], 16) & 0xFFF) if dual else 0
            arr.append((q0, q1))
        assert len(arr) == len(vecs), f"{mode}_ref_{k} len {len(arr)} != {len(vecs)}"
        refs[k] = arr
    return vecs, refs


def build_segments(n_vecs: int):
    """Build 8 segments covering 100% of 0..n_vecs-1 plus 1,170 CR-cadence bubbles in seg7_gapped."""
    assert 1 <= n_vecs < BUBBLE_SENTINEL
    segs = []
    if n_vecs <= STD_PAYLOAD_VALID - 4096:
        # Cover 100% of n_vecs in seg0..seg5; seg6 seeded perm; seg7 4096 gapped
        q, r = divmod(n_vecs, 6)
        cur = 0
        for i in range(6):
            sz = q + (1 if i < r else 0)
            segs.append((f"seg{i}_asc", [(1, idx) for idx in range(cur, cur + sz)]))
            cur += sz
        assert cur == n_vecs
        rem_perm = STD_PAYLOAD_VALID - n_vecs - 4096
        rng1 = random.Random(SEEDS[0])
        pool = list(range(n_vecs))
        perm_seq = []
        while len(perm_seq) < rem_perm:
            rng1.shuffle(pool)
            perm_seq.extend(pool)
        segs.append(("seg6_perm", [(1, idx) for idx in perm_seq[:rem_perm]]))

        rng2 = random.Random(SEEDS[1])
        pool2 = list(range(n_vecs))
        gapped_idx = []
        while len(gapped_idx) < 4096:
            rng2.shuffle(pool2)
            gapped_idx.extend(pool2)
        bub = []
        for k, idx in enumerate(gapped_idx[:4096]):
            bub.append((1, idx))
            if k % 7 == 3:
                for _b in range(1 + (k % 3)):
                    bub.append((0, BUBBLE_SENTINEL))
        segs.append(("seg7_gapped", bub))
        exp_valid = STD_PAYLOAD_VALID
    else:
        # Full-domain > 24,768 (e.g., LR 49,152): cover ALL n_vecs once!
        # seg0..seg6 cover 0..(n_vecs-4096-1), seg7 covers last 4,096 vectors with 1,170 CR bubbles.
        n_head = n_vecs - 4096
        q, r = divmod(n_head, 7)
        cur = 0
        for i in range(7):
            sz = q + (1 if i < r else 0)
            segs.append((f"seg{i}_asc", [(1, idx) for idx in range(cur, cur + sz)]))
            cur += sz
        assert cur == n_head
        # Seeded permutation of last 4,096 vectors (still covering 100% of n_head..n_vecs-1!)
        tail_vecs = list(range(n_head, n_vecs))
        random.Random(SEEDS[1]).shuffle(tail_vecs)
        bub = []
        for k, idx in enumerate(tail_vecs):
            bub.append((1, idx))
            if k % 7 == 3:
                for _b in range(1 + (k % 3)):
                    bub.append((0, BUBBLE_SENTINEL))
        segs.append(("seg7_gapped", bub))
        exp_valid = n_vecs

    tot_valid = sum(v for _, s in segs for v, _ in s)
    tot_bub = sum(1 - v for _, s in segs for v, _ in s)
    assert tot_valid == exp_valid, f"tot_valid={tot_valid} != {exp_valid}"
    assert tot_bub == 1170, f"tot_bub={tot_bub} != 1170"
    return segs


def build_image(segs, lat: int):
    words = []
    where = {}
    for name, seq in segs:
        start = len(words)
        # Preamble: lat + 4 valid samples of vector 0 (word = 0x0000 != 0xFFFF)
        words.extend([0] * (lat + 4))
        words.extend([(idx & 0xFFFF) if v else BUBBLE_SENTINEL for v, idx in seq])
        where[name] = [start, len(words) - start]
    assert len(words) <= 65536, f"image slots {len(words)} exceeds 65,536 STIM_AW=16!"
    return words, where


def max_ref_diff(refs, k: int, indices) -> int:
    r12, rk = refs[12], refs[k]
    m = 0
    for idx in indices:
        a0, a1 = r12[idx]
        b0, b1 = rk[idx]
        d = max(abs(s12(b0) - s12(a0)), abs(s12(b1) - s12(a1)))
        if d > m:
            m = d
    return m


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--mode", required=True, choices=("CR", "CV", "LR", "LV", "HR", "HV"))
    ap.add_argument("--vec-dir", default=str(DEFAULT_VEC_DIR))
    ap.add_argument("--out-dir", default="")
    args = ap.parse_args()
    mode = args.mode
    vec_dir = Path(args.vec_dir)
    out_dir = Path(args.out_dir) if args.out_dir else (DEFAULT_OUT_ROOT / mode.lower())
    out_dir.mkdir(parents=True, exist_ok=True)

    vecs, refs = load_mode_vectors(mode, vec_dir)
    n_rom = len(vecs)
    if n_rom <= 32768:
        rom_aw, rom_depth = 15, 32768
    else:
        rom_aw, rom_depth = 16, n_rom  # e.g. 49,152 for LR -> 48 BRAM36!
    assert n_rom <= rom_depth < BUBBLE_SENTINEL

    # 1. Write vector ROM hex: {x[11:0], y[11:0], z[11:0]}
    rom_path = out_dir / f"{mode.lower()}_vec_rom.hex"
    with rom_path.open("w", encoding="ascii") as f:
        for i in range(rom_depth):
            x, y, z = vecs[i] if i < n_rom else vecs[0]
            word36 = (x << 24) | (y << 12) | z
            f.write(f"{word36:09x}\n")

    # 2. Write binary reference tables REF[10..13]: uint32 per vector = (q1 << 12) | q0
    ref_shas = {}
    for k in (10, 11, 12, 13):
        rp = out_dir / f"{mode.lower()}_ref_{k}.bin"
        packed = struct.pack(f"<{n_rom}I", *[(q1 << 12) | q0 for q0, q1 in refs[k]])
        rp.write_bytes(packed)
        ref_shas[str(k)] = hashlib.sha256(packed).hexdigest()

    # 3. Build stimulus images for lat=14 (Unp/TMR) and lat=15 (RSR)
    segs = build_segments(n_rom)
    d_full = {str(k): max_ref_diff(refs, k, range(n_rom)) for k in (10, 11, 12, 13)}
    meta = {
        "mode": mode,
        "dual_out": mode in DUAL_OUT,
        "encoding": "sentinel_ffff",
        "bubble_sentinel": BUBBLE_SENTINEL,
        "orig_valid_vectors": n_rom,
        "rom_vectors": n_rom,
        "rom_aw": rom_aw,
        "rom_depth": rom_depth,
        "subset_note": f"full_valid_domain_{n_rom}",
        "vec_rom_file": rom_path.name,
        "vec_rom_sha256": hashlib.sha256(rom_path.read_bytes()).hexdigest(),
        "ref_sha256": ref_shas,
        "D_full": d_full,
        "D_tail": {},
        "images": {},
    }
    for tag, lat in (("lat14", 14), ("lat15", 15)):
        words, where = build_image(segs, lat)
        valid_indices = [w for w in words if w != BUBBLE_SENTINEL]
        assert len(set(valid_indices)) == n_rom, f"not all {n_rom} vectors covered!"
        if tag == "lat15":
            tail_idx = valid_indices[-TAIL:]
            meta["D_tail"] = {str(k): max_ref_diff(refs, k, tail_idx) for k in (10, 11, 12, 13)}
            meta["tail_unique_vectors"] = len(set(tail_idx))
        bin_p = out_dir / f"{mode.lower()}_stim_{tag}.bin"
        raw_w = struct.pack(f"<{len(words)}H", *words)
        bin_p.write_bytes(raw_w)
        hex_p = out_dir / f"{mode.lower()}_stim_{tag}.hex"
        hex_p.write_text("".join(f"{w:04x}\n" for w in words), encoding="ascii")
        meta["images"][tag] = {
            "lat": lat,
            "n_slots": len(words),
            "n_valid": len(valid_indices),
            "n_bubbles": len(words) - len(valid_indices),
            "unique_vectors_covered": len(set(valid_indices)),
            "where": where,
            "stim_bin": bin_p.name,
            "stim_sha256": hashlib.sha256(raw_w).hexdigest(),
        }
        print(f"STIM {mode} {tag}: rom={rom_depth}(AW={rom_aw}) slots={len(words)} "
              f"valid={len(valid_indices)} bubbles={len(words)-len(valid_indices)} "
              f"unique={len(set(valid_indices))}/{n_rom}")

    print(f"  D_full={meta['D_full']} D_tail={meta['D_tail']} tail_unique={meta.get('tail_unique_vectors')}")
    meta_p = out_dir / f"{mode.lower()}_meta.json"
    meta_p.write_text(json.dumps(meta, indent=2) + "\n", encoding="utf-8")
    print(f"Wrote {meta_p}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Shared fast board-transport & CR-aligned bit-exact verification library for multi-mode CORDIC SEU campaigns.

Aligned with HV_review.md §3 & §6 and TASK_fix.md §2:
  - Supports sentinel 0xFFFF bubble encoding (100% coverage up to 65,535 vectors, incl. LR 49,152)
    and optional legacy bit15=valid encoding ONLY for HV 5-target re-run on c5f50401.
  - 32-bit packed output word: `{stamp[7:0], o_q1[11:0], o_q0[11:0]}` (single-out modes have q1=0).
  - CR-aligned RSR evaluation:
      * HANG if EITHER Run A or Run B has n_out < n_expected -> U (recording exact u_step).
      * Primary wrong count `wrong_legal`: outputs matching NONE of REF[10..13] (CR LEGAL_TABLES).
      * Secondary `wrong_nact`: outputs differing from REF[n_act] (kept alongside for cross-check).
      * Lossless sparse output diff capture for offline re-scoring of any rule.
  - CR-aligned SEM & repair checks:
      * Checks `essential`/`uncorrectable` flags after SEM I and SEM N.
      * Checks SEM stays idle (`sem_idle=True`) before and after every injected run.
      * Accelerated 0.35 s quiet early-return window for plain `O SC 02 O>`, full 6.0 s wait on any anomaly.
  - Volatile JTAG-only reprogramming (NEVER touches configuration flash).
"""
from __future__ import annotations

import gzip
import hashlib
import importlib.util as _ilu
import json
import os
import re
import struct
import subprocess
import sys
import time
import zlib
from datetime import datetime, timezone
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import numpy as np

HOST_DIR = Path(__file__).resolve().parent
BOARD_DIR = HOST_DIR.parent
REPO_ROOT = BOARD_DIR.parents[1]

# Locate cseu host packages.  Environment variables take precedence; the
# historical lab-machine paths remain only as backwards-compatible defaults so
# existing run copies keep their semantics (TASK_fix2 mechanical item).
MODES_ROOT = Path(os.environ.get("MODES_ROOT", str(REPO_ROOT)))
V32S_ROOT = Path(os.environ.get("V32S_ROOT", "/home/xdu/l/cordic_seu_work/20261123-lab-rsr-v32s/src"))
CSEU_EXPORT = Path(os.environ.get("CSEU_EXPORT", "/home/xdu/JuWade_research/cordic_error/xidian-cordic-seu-export"))
_CAND_HOST_DIRS = [
    MODES_ROOT / "host",
    V32S_ROOT / "host",
    CSEU_EXPORT / "host",
]
for _p in _CAND_HOST_DIRS:
    if _p.is_dir() and str(_p) not in sys.path:
        sys.path.append(str(_p))

from cseu import proto as P                  # noqa: E402
from cseu import udp as U                    # noqa: E402
from cseu.board import Board, BoardError     # noqa: E402
import cseu_rsr_v32 as R32                   # noqa: E402

# Load export proto standalone so TMR_STAT (0x17) is always available regardless
# of sys.path order.  The exact external proto.py used on the lab host is pinned
# by path + SHA-256 in rsr_modes/board/host/PROTO-PIN.txt (TASK_fix2; do not
# copy the export tree into the repository).
_EPROTO_CANDS = [
    MODES_ROOT / "host" / "cseu" / "proto.py",
    CSEU_EXPORT / "host" / "cseu" / "proto.py",
]
EPROTO = None
EPROTO_PATH = None
for _ep in _EPROTO_CANDS:
    if _ep.is_file() and "req_tmr_stat" in _ep.read_text(encoding="utf-8", errors="ignore"):
        _spec = _ilu.spec_from_file_location("cseu_proto_tmrd", _ep)
        EPROTO = _ilu.module_from_spec(_spec)
        sys.modules[_spec.name] = EPROTO
        _spec.loader.exec_module(EPROTO)
        EPROTO_PATH = _ep
        break
assert EPROTO is not None, "Could not locate proto.py containing req_tmr_stat"

VIVADO_BIN = os.environ.get("VIVADO", "/tools/Xilinx/Vivado/2018.3/bin/vivado")
_PROG_CANDS = [
    MODES_ROOT / "vivado" / "program_k7_volatile.tcl",
    CSEU_EXPORT / "vivado" / "program_k7_volatile.tcl",
]
PROG_VOLATILE_TCL = next((p for p in _PROG_CANDS if p.is_file()), _PROG_CANDS[-1])

# Accelerated SEM timings (approved in speedup_verify/ & TASK_fix.md §4)
T_I, T_N, T_S, T_O = 3000, 3000, 3000, 8000
REPORT_WAIT_S = 6.0
REPORT_QUIET_WAIT_S = 0.35
REPORT_SETTLE_S = 0.5
REPORT_POLL_S = 0.01
T_INJ_S = 3.0
POLL_S = 0.005
REPORT_OK_TOKENS = {"O", "SC 02", "O>"}
PLAIN_O = "O SC 02 O>"

_LA_RE = re.compile(r"LA\s*([0-9A-Fa-f]{8,10})")
_BT_RE = re.compile(r"BT\s*([0-9A-Fa-f]{2,4})")

TAIL = 8192
FLUSH_SLOTS = 64
DRAIN_LAT14 = 22
DRAIN_LAT15 = 23
BUBBLE_SENTINEL = 0xFFFF
ALARM_WHY_STAGE = {1: "span", 2: "rmax", 3: "ndec"}


class StopCampaign(Exception):
    pass


class ReprogramNeeded(Exception):
    def __init__(self, message: str, step: str = "unknown"):
        super().__init__(message)
        self.step = step


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def sha256_bytes(b: bytes) -> str:
    return hashlib.sha256(b).hexdigest()


def sha256_file(p: Path) -> str:
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for blk in iter(lambda: f.read(1 << 20), b""):
            h.update(blk)
    return h.hexdigest()


def s12_arr(u: np.ndarray) -> np.ndarray:
    v = (u.astype(np.int32) & 0xFFF)
    return np.where(v >= 0x800, v - 0x1000, v)


def sem_flags(st: dict) -> List[str]:
    return [k for k in ("essential", "uncorrectable") if st.get(k)]


def obs_clean(st: dict) -> bool:
    return bool(st.get("observation")) and not st.get("sem_idle") and not sem_flags(st)


def state_text(st: dict) -> str:
    return "+".join(k for k in ("observation", "sem_idle", "essential", "uncorrectable", "injection") if st.get(k)) or "none"


def parse_sem_report(t: str) -> dict:
    las = _LA_RE.findall(t)
    return {"la": las[-1].upper() if las else None, "cor": "COR" in t.upper()}


def alarm_why_str(*runs) -> str:
    if not any(r.get("stat", {}).get("alarm") for r in runs):
        return "-"
    whys = []
    for r in runs:
        for _stp, et, stg, _cand in r.get("events", []):
            if et in (4, 5, 6) and stg in ALARM_WHY_STAGE and ALARM_WHY_STAGE[stg] not in whys:
                whys.append(ALARM_WHY_STAGE[stg])
    return "+".join(whys) or "-"


def parse_crc_u32(val) -> int:
    if isinstance(val, int):
        return val & 0xFFFFFFFF
    return int(str(val), 16) & 0xFFFFFFFF


def reprogram_volatile(bit_path: Path, log_path: Path, vivado_bin: str = VIVADO_BIN) -> None:
    """Volatile JTAG-only reprogramming (NEVER touches configuration flash)."""
    log_path.parent.mkdir(parents=True, exist_ok=True)
    cmd = [vivado_bin, "-mode", "batch", "-nojournal", "-log", str(log_path),
           "-source", str(PROG_VOLATILE_TCL), "-tclargs", str(bit_path)]
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
    if res.returncode != 0 or "K7_VOLATILE_PROGRAMMED" not in res.stdout:
        raise StopCampaign(f"volatile reprogram failed rc={res.returncode}: {res.stdout[-300:]} {res.stderr[-300:]}")
    time.sleep(1.5)


class SparseDiffWriter:
    """Append-friendly gzipped JSONL writer for lossless sparse output diffs (supports resume)."""

    def __init__(self, path: Path):
        self.path = path
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self._gz = gzip.open(self.path, "ab", compresslevel=6)

    def write(self, rec: dict) -> None:
        self._gz.write((json.dumps(rec, separators=(",", ":")) + "\n").encode("utf-8"))
        self._gz.flush()

    def close(self) -> None:
        try:
            self._gz.close()
        except Exception:
            pass


class ModeStimRef:
    """Loads mode stimulus image & pre-unpacked numpy reference arrays REF[10..13]."""

    def __init__(self, mode: str, lat_tag: str, stim_dir: Optional[Path] = None,
                 legacy_bit15: bool = False):
        self.mode = mode.upper()
        self.lat_tag = lat_tag
        self.stim_dir = Path(stim_dir) if stim_dir else (BOARD_DIR / "stim" / self.mode.lower())
        self.meta = json.loads((self.stim_dir / f"{self.mode.lower()}_meta.json").read_text(encoding="utf-8"))
        self.dual_out: bool = bool(self.meta["dual_out"])
        self.n_rom: int = int(self.meta["rom_vectors"])
        self.img_meta = self.meta["images"][lat_tag]
        self.lat: int = int(self.img_meta["lat"])
        self.legacy_bit15 = legacy_bit15 or (self.meta.get("encoding", "bit15") != "sentinel_ffff")

        raw_stim = (self.stim_dir / self.img_meta["stim_bin"]).read_bytes()
        n_slots = len(raw_stim) // 2
        self.words: List[int] = list(struct.unpack(f"<{n_slots}H", raw_stim))
        self.n_slots = n_slots
        assert n_slots == self.img_meta["n_slots"]

        if self.legacy_bit15:
            valid_slots = [(k, w & 0x7FFF) for k, w in enumerate(self.words) if (w >> 15) & 1]
        else:
            valid_slots = [(k, w) for k, w in enumerate(self.words) if w != BUBBLE_SENTINEL]

        self.valid_idx = np.array([idx for _, idx in valid_slots], dtype=np.int32)
        self.exp_stamps = np.array([k + 1 + self.lat for k, _ in valid_slots], dtype=np.int64)
        self.exp_stamps8 = (self.exp_stamps & 0xFF).astype(np.uint32)
        self.n_valid = len(valid_slots)
        assert self.n_valid == self.img_meta["n_valid"]

        # Reference tables REF[10..13]: packed24 = (q1 << 12) | q0
        self.ref_packed: Dict[int, np.ndarray] = {}
        self.ref_q0s: Dict[int, np.ndarray] = {}
        self.ref_q1s: Dict[int, np.ndarray] = {}
        self.stream_packed: Dict[int, np.ndarray] = {}
        self.stream_q0s: Dict[int, np.ndarray] = {}
        self.stream_q1s: Dict[int, np.ndarray] = {}

        for k in (10, 11, 12, 13):
            rb = (self.stim_dir / f"{self.mode.lower()}_ref_{k}.bin").read_bytes()
            arr = np.frombuffer(rb, dtype="<u4") & np.uint32(0xFFFFFF)
            assert len(arr) == self.n_rom
            self.ref_packed[k] = arr
            q0s = s12_arr(arr & np.uint32(0xFFF))
            q1s = s12_arr((arr >> np.uint32(12)) & np.uint32(0xFFF))
            self.ref_q0s[k] = q0s
            self.ref_q1s[k] = q1s
            self.stream_packed[k] = arr[self.valid_idx]
            self.stream_q0s[k] = q0s[self.valid_idx]
            self.stream_q1s[k] = q1s[self.valid_idx]

        # Precompute D_tail[n] = max |REF[n] - REF[12]| over final TAIL outputs (CR tolerance_v4.py)
        t0 = max(0, self.n_valid - TAIL)
        self.D_tail: Dict[int, int] = {}
        for k in (10, 11, 12, 13):
            dq0 = np.abs(self.stream_q0s[k][t0:] - self.stream_q0s[12][t0:])
            dq1 = np.abs(self.stream_q1s[k][t0:] - self.stream_q1s[12][t0:])
            self.D_tail[k] = int(np.max(np.maximum(dq0, dq1)))

        self.golden_words_12 = ((self.exp_stamps8 << np.uint32(24)) | self.stream_packed[12]).astype("<u4")
        self.golden_raw_12 = self.golden_words_12.tobytes()
        self.golden_sha256_12 = sha256_bytes(self.golden_raw_12)
        self.golden_crc_12 = zlib.crc32(self.golden_raw_12) & 0xFFFFFFFF

    def eval_static_run(self, raw: bytes, summary: dict, n_slots_override: Optional[int] = None,
                        return_sparse: bool = False):
        """Evaluate Unp / TMR-D run output against REF[12] and static timestamps."""
        if n_slots_override is not None:
            if self.legacy_bit15:
                vs = [(k, w & 0x7FFF) for k, w in enumerate(self.words[:n_slots_override]) if (w >> 15) & 1]
            else:
                vs = [(k, w) for k, w in enumerate(self.words[:n_slots_override]) if w != BUBBLE_SENTINEL]
            vidx = np.array([idx for _, idx in vs], dtype=np.int32)
            n_exp = len(vs)
            exp_p = self.ref_packed[12][vidx]
            exp_st8 = np.array([(k + 1 + self.lat) & 0xFF for k, _ in vs], dtype=np.uint32)
            exp_q0s = self.ref_q0s[12][vidx]
            exp_q1s = self.ref_q1s[12][vidx]
        else:
            n_exp = self.n_valid
            exp_p = self.stream_packed[12]
            exp_st8 = self.exp_stamps8
            exp_q0s = self.stream_q0s[12]
            exp_q1s = self.stream_q1s[12]

        words = np.frombuffer(raw, dtype="<u4") if raw else np.empty(0, dtype="<u4")
        n_out = len(words)
        crc_ok = (zlib.crc32(raw) & 0xFFFFFFFF) == parse_crc_u32(summary["crc"])
        m = min(n_out, n_exp)

        sparse = None
        if m > 0:
            got_p = words[:m] & np.uint32(0xFFFFFF)
            got_st8 = (words[:m] >> np.uint32(24)) & np.uint32(0xFF)
            diff_val_mask = got_p != exp_p[:m]
            diff_st_mask = got_st8 != exp_st8[:m]
            diff_golden = int(np.count_nonzero(diff_val_mask))
            diff_stamps = int(np.count_nonzero(diff_st_mask))
            err_mask = diff_val_mask | diff_st_mask
            n_err_words = int(np.count_nonzero(err_mask))
            if return_sparse:
                bad_i = np.flatnonzero(err_mask)
                diffs = [[int(i), int(words[i])] for i in bad_i]
                if n_out > n_exp:
                    diffs.extend([[int(i), int(words[i])] for i in range(n_exp, n_out)])
                sparse = {"n_out": n_out, "n_expected": n_exp, "base_ref": 12, "diffs": diffs}
            if diff_golden > 0:
                idx_bad = np.flatnonzero(diff_val_mask)
                first_err = int(idx_bad[0])
                last_err = int(idx_bad[-1])
                gq0 = s12_arr(got_p[idx_bad] & np.uint32(0xFFF))
                gq1 = s12_arr((got_p[idx_bad] >> np.uint32(12)) & np.uint32(0xFFF))
                dq = np.maximum(np.abs(gq0 - exp_q0s[idx_bad]), np.abs(gq1 - exp_q1s[idx_bad]))
                max_abs_lsb = int(np.max(dq))
                gt32 = int(np.count_nonzero(dq > 32))
            else:
                first_err, last_err, max_abs_lsb, gt32 = -1, -1, 0, 0
        else:
            diff_golden, diff_stamps, n_err_words = n_exp, n_exp, n_exp
            first_err = 0 if n_exp > 0 else -1
            last_err = n_exp - 1
            max_abs_lsb = 4095 if n_exp > 0 else 0
            gt32 = n_exp
            if return_sparse:
                sparse = {"n_out": n_out, "n_expected": n_exp, "base_ref": 12, "diffs": []}

        count_err = (n_out != n_exp) or (int(summary.get("n_out", n_out)) != n_exp) or (int(summary.get("out_words", n_out)) != n_exp)
        proto_err = (
            (not crc_ok)
            or bool(summary.get("underflow", 0))
            or bool(summary.get("fifo_ovf", 0))
            or bool(summary.get("out_ovf", 0))
        )
        ok = (not count_err) and (not proto_err) and (diff_golden == 0) and (diff_stamps == 0)
        res = {
            "ok": ok,
            "n_out": n_out,
            "n_expected": n_exp,
            "crc_ok": crc_ok,
            "diff_golden": diff_golden,
            "diff_stamps": diff_stamps,
            "n_err_words": n_err_words,
            "first_err": first_err,
            "last_err": last_err,
            "max_abs_lsb": max_abs_lsb,
            "gt32": gt32,
            "f_gt32": int(max_abs_lsb > 32 or count_err or proto_err or diff_stamps > 0),
            "err_value": int(diff_golden > 0),
            "err_count": int(count_err),
            "err_stamp": int(diff_stamps > 0),
            "err_proto": int(proto_err),
            "out_sha256": sha256_bytes(raw),
        }
        return (res, sparse) if return_sparse else res

    def eval_rsr_run(self, raw: bytes, summary: dict, n_act: int, return_sparse: bool = False):
        """CR-aligned RSR run evaluation:
          - `hang` = True whenever n_out < n_expected (or summary n_out/out_words < n_expected)
          - `wrong` (= `wrong_legal`): outputs matching NONE of REF[10..13] (CR LEGAL_TABLES)
          - `wrong_nact`: outputs differing from REF[n_act] (retained for cross-check)
          - `tail_bad`: mismatches in final TAIL=8192 outputs vs REF[n_act] (Clause ii)
          - Lossless piecewise sparse output diff vs REF[12] / REF[n_act] when return_sparse=True
        """
        n_exp = self.n_valid
        words = np.frombuffer(raw, dtype="<u4") if raw else np.empty(0, dtype="<u4")
        n_out = len(words)
        crc_ok = (zlib.crc32(raw) & 0xFFFFFFFF) == parse_crc_u32(summary["crc"])
        hang = (n_out < n_exp) or (int(summary.get("n_out", n_out)) < n_exp) or (int(summary.get("out_words", n_out)) < n_exp)

        ref_k = n_act if n_act in (10, 11, 12, 13) else 12
        exp_p_act = self.stream_packed[ref_k]
        exp_p_12 = self.stream_packed[12]
        exp_q0_act, exp_q1_act = self.stream_q0s[ref_k], self.stream_q1s[ref_k]
        exp_q0_12, exp_q1_12 = self.stream_q0s[12], self.stream_q1s[12]

        m = min(n_out, n_exp)
        got_p = (words[:m] & np.uint32(0xFFFFFF)) if m > 0 else np.empty(0, dtype=np.uint32)
        sparse = None

        if m > 0:
            # 1) CR LEGAL_TABLES=(10,11,12,13) wrong words (primary `wrong` for Clause i & Fig 11!)
            legal_mask = (
                (got_p == self.stream_packed[10][:m])
                | (got_p == self.stream_packed[11][:m])
                | (got_p == self.stream_packed[12][:m])
                | (got_p == self.stream_packed[13][:m])
            )
            diff_leg = ~legal_mask
            wrong_legal = int(np.count_nonzero(diff_leg))
            if wrong_legal > 0:
                idx_l = np.flatnonzero(diff_leg)
                first_wrong_legal = int(idx_l[0])
                last_wrong_legal = int(idx_l[-1])
                gq0 = s12_arr(got_p[idx_l] & np.uint32(0xFFF))
                gq1 = s12_arr((got_p[idx_l] >> np.uint32(12)) & np.uint32(0xFFF))
                dq = np.maximum(np.abs(gq0 - exp_q0_act[idx_l]), np.abs(gq1 - exp_q1_act[idx_l]))
                maxerr_legal = int(np.max(dq))
                gt32_legal = int(np.count_nonzero(dq > 32))
            else:
                first_wrong_legal, last_wrong_legal, maxerr_legal, gt32_legal = -1, -1, 0, 0

            # 2) Whole-run diff vs REF[n_act] (retained alongside for cross-check)
            diff_act = got_p != exp_p_act[:m]
            wrong_nact = int(np.count_nonzero(diff_act))
            if wrong_nact > 0:
                idx_a = np.flatnonzero(diff_act)
                first_wrong_nact, last_wrong_nact = int(idx_a[0]), int(idx_a[-1])
            else:
                first_wrong_nact, last_wrong_nact = -1, -1

            # 3) Whole-run diff vs REF[12] (for touch detection)
            diff_12 = got_p != exp_p_12[:m]
            diff_ref12 = int(np.count_nonzero(diff_12))

            # 4) Clause (ii): final TAIL=8192 outputs vs REF[n_act].  When a run
            # emits extra words (rule-X failure mechanism), CR reads ONLY the first
            # n_valid words for tail statistics; the extra words remain in the lossless
            # sparse record but must not force tail_maxerr=4095 (FIX_review §4.6).
            t0 = max(0, n_exp - TAIL)
            if (not hang) and n_out >= n_exp and n_act in (10, 11, 12, 13):
                tail_got = got_p[t0:n_exp]
                tail_diff_act = tail_got != exp_p_act[t0:n_exp]
                tail_bad = int(np.count_nonzero(tail_diff_act))
                if tail_bad > 0:
                    ti = np.flatnonzero(tail_diff_act) + t0
                    tq0 = s12_arr(got_p[ti] & np.uint32(0xFFF))
                    tq1 = s12_arr((got_p[ti] >> np.uint32(12)) & np.uint32(0xFFF))
                    tdq = np.maximum(np.abs(tq0 - exp_q0_act[ti]), np.abs(tq1 - exp_q1_act[ti]))
                    tail_maxerr = int(np.max(tdq))
                    tail_bad32 = int(np.count_nonzero(tdq > 32))
                else:
                    tail_maxerr, tail_bad32 = 0, 0
                tail_diff_12 = tail_got != exp_p_12[t0:n_exp]
                if np.any(tail_diff_12):
                    ti12 = np.flatnonzero(tail_diff_12) + t0
                    tq0 = s12_arr(got_p[ti12] & np.uint32(0xFFF))
                    tq1 = s12_arr((got_p[ti12] >> np.uint32(12)) & np.uint32(0xFFF))
                    tdq12 = np.maximum(np.abs(tq0 - exp_q0_12[ti12]), np.abs(tq1 - exp_q1_12[ti12]))
                    tail_maxerr_ref12 = int(np.max(tdq12))
                else:
                    tail_maxerr_ref12 = 0
            else:
                tail_bad = abs(n_exp - n_out) + wrong_nact
                tail_maxerr, tail_bad32, tail_maxerr_ref12 = 4095, tail_bad, 4095

            # 5) Lossless sparse output diff (piecewise REF[12] before switch_idx, REF[n_act] after)
            if return_sparse:
                if ref_k == 12:
                    sw = 0
                    base_arr = exp_p_12[:m]
                else:
                    # Pick optimal switch_idx minimizing mismatches (0 for Run B where all is REF[n_act])
                    m12 = (got_p == exp_p_12[:m]).astype(np.int32)
                    mk = (got_p == exp_p_act[:m]).astype(np.int32)
                    # Score of switch at s = sum(m12[:s]) + sum(mk[s:])
                    # = total_mk + cumsum(m12 - mk)
                    delta = np.cumsum(m12 - mk)
                    best_i = int(np.argmax(delta))
                    sw = (best_i + 1) if delta[best_i] > 0 else 0
                    base_arr = np.empty(m, dtype=np.uint32)
                    base_arr[:sw] = exp_p_12[:sw]
                    base_arr[sw:] = exp_p_act[sw:m]
                bad_s = np.flatnonzero(got_p != base_arr)
                diffs = [[int(i), int(words[i])] for i in bad_s]
                if n_out > n_exp:
                    diffs.extend([[int(i), int(words[i])] for i in range(n_exp, n_out)])
                sparse = {
                    "n_out": n_out, "n_expected": n_exp,
                    "base_before": 12, "switch_idx": sw, "base_after": ref_k,
                    "diffs": diffs,
                }
        else:
            wrong_legal, first_wrong_legal, last_wrong_legal, maxerr_legal, gt32_legal = n_exp, 0, n_exp - 1, 4095, n_exp
            wrong_nact, first_wrong_nact, last_wrong_nact = n_exp, 0, n_exp - 1
            diff_ref12 = n_exp
            tail_bad, tail_maxerr, tail_bad32, tail_maxerr_ref12 = TAIL, 4095, TAIL, 4095
            if return_sparse:
                sparse = {"n_out": n_out, "n_expected": n_exp, "base_before": 12, "switch_idx": 0, "base_after": ref_k, "diffs": []}

        res = {
            "n_out": n_out,
            "n_expected": n_exp,
            "crc_ok": crc_ok,
            "hang": hang,
            "n_act": n_act,
            # Primary CR-aligned fields (LEGAL_TABLES = 10..13)
            "wrong": wrong_legal,
            "wrong_legal": wrong_legal,
            "first_wrong": first_wrong_legal,
            "last_wrong": last_wrong_legal,
            "maxerr_legal": maxerr_legal,
            "gt32": gt32_legal,
            # Secondary REF[n_act] fields (cross-check)
            "wrong_nact": wrong_nact,
            "first_wrong_nact": first_wrong_nact,
            "last_wrong_nact": last_wrong_nact,
            "diff_ref12": diff_ref12,
            # Clause (ii) tail fields
            "tail_bad": tail_bad,
            "tail_maxerr": tail_maxerr,
            "tail_bad32": tail_bad32,
            "tail_maxerr_ref12": tail_maxerr_ref12,
            "out_sha256": sha256_bytes(raw),
        }
        return (res, sparse) if return_sparse else res


class FastModeBoard:
    """Persistent UART + UDP board session with CR-aligned SEM/repair verification + 0.35 s quiet window."""

    def __init__(self, port: str, udp_iface: str, rsr: bool = False,
                 report_quiet_wait_s: float = REPORT_QUIET_WAIT_S):
        self.port = port
        self.udp_iface = udp_iface
        self.rsr = rsr
        self.report_quiet_wait_s = report_quiet_wait_s
        self.b = R32.RsrBoardV31(port) if rsr else Board(port)
        if not rsr:
            self.b.tmr_stat = lambda: EPROTO.parse_tmr_stat(self.b.call(EPROTO.req_tmr_stat()).payload)
        self.udp_addrs = U.iface_addrs(udp_iface) if udp_iface else None
        self.udp_tag = 0

    def close(self) -> None:
        try:
            self.b.close()
        except Exception:
            pass

    def configure_net(self) -> None:
        if self.udp_addrs:
            self.b.net_cfg(self.udp_addrs[0], self.udp_addrs[1])

    def load_stim_verified(self, words: List[int]) -> int:
        self.b.load_stim(words, base=0)
        crc_got = self.b.crc_stim(0, len(words))
        crc_exp = P.crc_words16(words)
        if crc_got != crc_exp:
            raise StopCampaign(f"stim CRC mismatch got=0x{crc_got:08x} exp=0x{crc_exp:08x}")
        return crc_got

    def read_out(self, n: int, both: bool = False) -> Tuple[bytes, dict]:
        if not n:
            return b"", {}
        if not self.udp_addrs:
            return self.b.read_out_raw(0, n), {"mode": "uart"}
        self.udp_tag = (self.udp_tag % 60000) + 1
        raw, st = U.udp_read_out(self.b, 0, n, self.udp_tag, self.udp_addrs[0], self.udp_addrs[1])
        info = {k: st.get(k) for k in ("resends", "rdout_fallback_words", "primary_missing_words")}
        if both:
            raw_uart = self.b.read_out_raw(0, n)
            info["udp_equal_uart"] = (raw == raw_uart)
        return raw, info

    def sem(self, cmd: str, ms: int) -> Tuple[str, dict]:
        rep = self.b.sem(cmd, ms)
        return rep.payload.decode("ascii", "replace"), rep.status()

    def wait_injection_done(self, n_text: str, limit_s: float = T_INJ_S) -> Tuple[bool, str, dict]:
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

    @staticmethod
    def _report_active(text: str, st: Optional[dict] = None,
                       base_ess: bool = False, base_unc: bool = False) -> bool:
        tokens = [t.strip() for t in re.split(r"[\r\n]+", text) if t.strip()]
        if any(t not in REPORT_OK_TOKENS for t in tokens):
            return True
        if st is not None and (
            not st.get("observation") or st.get("sem_idle") or st.get("correction")
            or st.get("classification") or st.get("injection")
            or (st.get("essential") and not base_ess)
            or (st.get("uncorrectable") and not base_unc)
        ):
            return True
        return False

    def drain_report(self, initial: str, until_s: float = REPORT_WAIT_S,
                     quiet_s: Optional[float] = None, base_status: Optional[dict] = None) -> Tuple[str, dict]:
        text = initial
        t_start = time.monotonic()
        t_end = t_start + until_s
        q = self.report_quiet_wait_s if quiet_s is None else quiet_s
        t_quiet_end = t_start + min(q, until_s)
        base_ess = bool(base_status.get("essential")) if base_status else False
        base_unc = bool(base_status.get("uncorrectable")) if base_status else False
        settle_end = None
        last_st = None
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
            if t_now >= t_quiet_end and not self._report_active(text, last_st, base_ess, base_unc):
                rep = self.b.sem_read()
                text += rep.payload.decode("ascii", "replace")
                last_st = rep.status()
                if not self._report_active(text, last_st, base_ess, base_unc):
                    break
                continue
            time.sleep(REPORT_POLL_S)
            rep = self.b.sem_read()
            text += rep.payload.decode("ascii", "replace")
            last_st = rep.status()
        if last_st is None:
            last_st = self.b.status().status()
        return text, last_st

    def ensure_obs_clean(self, step: str = "pre_obs") -> dict:
        st = self.b.status().status()
        if obs_clean(st):
            return st
        o_txt, st = self.sem("O", T_O)
        o_txt, st = self.drain_report(o_txt, until_s=2.0, quiet_s=self.report_quiet_wait_s)
        if not obs_clean(st):
            raise ReprogramNeeded(f"SEM not obs_clean: {state_text(st)} rep={o_txt!r}", step=step)
        return st

    def assert_sem_idle(self, step: str) -> dict:
        """CR check: SEM must stay idle (NOT observing) with no essential/uncorrectable flags
        before & after injected runs (v4p_v4_scout.py run status check)."""
        st = self.b.status().status()
        if (not st.get("sem_idle")) or st.get("observation") or st.get("injection") or sem_flags(st):
            raise ReprogramNeeded(f"SEM not clean idle at {step}: {state_text(st)}", step=step)
        return st

    def sem_inject_bit(self, sem_n: str, step_prefix: str = "inject") -> dict:
        """SEM I -> N <sem_n> with strict SC 10..SC 00..I> and essential-flag checks (CR §4.6)."""
        st_cur = self.b.status().status()
        i_txt = ""
        if not st_cur.get("sem_idle"):
            i_txt, st_i = self.sem("I", T_I)
            if not st_i.get("sem_idle") or sem_flags(st_i):
                raise ReprogramNeeded(f"SEM I bad status: {state_text(st_i)} txt={i_txt!r}", step=f"{step_prefix}_I")
        elif sem_flags(st_cur):
            raise ReprogramNeeded(f"SEM flags set before N: {state_text(st_cur)}", step=f"{step_prefix}_I")

        n_txt, _ = self.sem(f"N {sem_n}", T_N)
        ok, tail, st_n = self.wait_injection_done(n_txt, T_INJ_S)
        full_n = n_txt + tail
        if not ok or sem_flags(st_n):
            raise ReprogramNeeded(
                f"SEM N {sem_n} unconfirmed/flagged: ok={ok} {state_text(st_n)} txt={full_n!r}",
                step=f"{step_prefix}_N",
            )
        return {"i_txt": i_txt.strip(), "n_txt": full_n.strip(), "st_after": state_text(st_n)}

    def sem_repair_bits(self, sem_ns: List[str]) -> dict:
        """Flip back 1 or 2 injected bits in reverse order -> S -> O and confirm plain O SC 02 O>."""
        st_cur = self.b.status().status()
        if not st_cur.get("sem_idle"):
            i_txt, st_i = self.sem("I", T_I)
            if not st_i.get("sem_idle") or sem_flags(st_i):
                raise ReprogramNeeded(f"repair SEM I failed: {state_text(st_i)} {i_txt!r}", step="repair_I")
        flips = []
        for sn in reversed(sem_ns):
            n_txt, _ = self.sem(f"N {sn}", T_N)
            ok, tail, st_n = self.wait_injection_done(n_txt, T_INJ_S)
            if not ok or sem_flags(st_n):
                raise ReprogramNeeded(
                    f"repair N {sn} unconfirmed/flagged: ok={ok} {state_text(st_n)} {(n_txt+tail)!r}",
                    step="repair_N",
                )
            flips.append((sn, (n_txt + tail).strip()))
        s_txt, _ = self.sem("S", T_S)
        o_txt, st0 = self.sem("O", T_O)
        o_full, st_o = self.drain_report(o_txt, until_s=REPORT_WAIT_S,
                                         quiet_s=self.report_quiet_wait_s, base_status=st0)
        o_norm = " ".join(o_full.split())
        clean = obs_clean(st_o) and (o_norm == PLAIN_O)
        return {
            "flips": flips,
            "s_txt": s_txt.strip(),
            "o_txt": o_norm,
            "clean": clean,
            "obs_clean": obs_clean(st_o),
            "st_after": state_text(st_o),
            "parsed": parse_sem_report(o_full),
        }

    def rsr_health(self, sr: ModeStimRef, n_act: int, en: bool, dwell: int = 16,
                   check_uart_eq: bool = False) -> dict:
        """Run one full-image RSR health pass and apply the CR v4p health checklist
        (v4p_v4_scout.py:331-345 plus confirm_repair's obs_clean checks):
        exact output stream, mask/mis/nevents/alarm all clear, roving true, run-summary
        mismatch/lat_err/underflow/fifo_ovf/out_ovf all zero, obs_clean before/after,
        and optionally UART == UDP for the en0 post-reprogram pass."""
        st_before = self.b.status().status()
        self.b.rsr_cfg(en=en, dwell=dwell, clear=True)
        stat_before = self.b.rsr_stat()
        s = self.b.run(0, sr.n_slots, 0, 1, DRAIN_LAT15)
        raw, udp = self.read_out(s["out_words"], both=check_uart_eq)
        st = self.b.rsr_stat()
        ev_log = self.b.rsr_ev(0, min(st["nevents"], 128)) if st["nevents"] else []
        ev = sr.eval_rsr_run(raw, s, n_act=n_act)
        st_after = self.b.status().status()

        reasons = []
        if not obs_clean(st_before):
            reasons.append("obs_before:" + state_text(st_before))
        if not obs_clean(st_after):
            reasons.append("obs_after:" + state_text(st_after))
        if ev["wrong_nact"] != 0:
            reasons.append(f"wrong_nact={ev['wrong_nact']}")
        if ev["n_out"] != sr.n_valid:
            reasons.append(f"n_out={ev['n_out']} exp={sr.n_valid}")
        if not ev["crc_ok"]:
            reasons.append("crc")
        for key, expect in (("mask", 0), ("mis", 0), ("nevents", 0)):
            if st.get(key) != expect:
                reasons.append(f"{key}={st.get(key)}")
        if st.get("alarm"):
            reasons.append("alarm")
        if st.get("roving") is not True:
            reasons.append(f"roving={st.get('roving')}")
        for key in ("mismatch", "lat_err", "underflow"):
            if int(s.get(key, 0)) != 0:
                reasons.append(f"{key}={s.get(key)}")
        for key in ("fifo_ovf", "out_ovf"):
            if bool(s.get(key, False)):
                reasons.append(key)
        if check_uart_eq and not udp.get("udp_equal_uart", True):
            reasons.append("udp_ne_uart")

        return {
            "ok": not reasons,
            "reasons": reasons,
            "summary": s,
            "udp": udp,
            "stat": st,
            "stat_before": stat_before,
            "eval": ev,
            "events": [[x["stamp"], x["type"], x["stage"], x["cand"]] for x in ev_log],
            "status_before": st_before,
            "status_after": st_after,
            "out_sha256": sha256_bytes(raw),
        }

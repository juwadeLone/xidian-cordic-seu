# -*- coding: utf-8 -*-
"""Board health check of the frozen DUT (frozen spec D008 §5 items 5-6; plan V2 stage 1 item 7).

    python host/health_check.py --port /dev/ttyACM0 --expect-usr <hex8> --expect-dna <hex15> \
        --out <dir> [--repeat 1]

The board must already hold the build (JTAG volatile programming is a separate step of the task).
Per repetition: PING (USR_ACCESS, DNA, parameters) -> load the frozen stimulus image -> CRC check
-> RUN the whole sequence set at m = 1 -> RUN the ascending sequence at m = 3 -> read every output
word -> compare value and stamp of each output with the bit-exact model's expectation, and the
on-chip counters and CRC with the host's.  SEM status is read with "S" (no injection here).
Writes <out>/health_<i>.json (+ raw output words, gzip) and prints HEALTH PASS|FAIL; exit 0 on PASS.

--image e5 (FREEZE_v1 §6 E5, D041; tasks 20261111-lab-e5health, -e5udp): load the E5 image instead (S's image
followed by the four new sequences, host/cseu/stim.py layout_e5), run S's two runs exactly as above,
then a third run at m = 1 over the new sequences with its outputs after S's 33,131 words; read all
49,591 words and check the third run's outputs, stamps, counters and CRC against the model too.
The default (--image S) is unchanged.
"""
from __future__ import annotations

import argparse
import gzip
import hashlib
import os
import json
import struct
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from cseu import proto as P  # noqa: E402
from cseu import stim as S  # noqa: E402
from cseu.board import Board  # noqa: E402

DRAIN = S.LATENCY + 8
# frozen inputs (D008): golden table c1_expected.hex, and the board stimulus image of stim.layout()
# (eight sequences, each with its own 19-sample preamble; 30186 words, hashed as one "%04x\n" line per word)
GOLDEN_SHA256 = "9aca9e5fcb561314190211ceaa9d15da7ef841d26768567c195ce13649cf9a8c"
STIM_SHA256 = "268d3dc03972b1119db7d72bf1b0fd044c77fac562b14eae2c3b995e62b28d52"
# S image at DUT_LATENCY = 28 (TMR build, task 20261119-tmr-t45): 30,290 words
STIM_TMR_SHA256 = "3cbd8fd1dca44c0e26d842ba48a92c69710d2f3572a024c76ae9df9eed5e6a39"
# S image at DUT_LATENCY = 14 (Tc2-D): 30,178 words
STIM_TC2_SHA256 = "81727b505c722f0f6cf4f2b432d1bc064e59b98fbdb1d1a4c3f62f0076812b47"
# E5 image (stim.layout_e5(): S's image + perm_20261111, perm_20261112, step_1229, quad_3_4; 46646 words)
STIM_E5_SHA256 = "6af4dce4969d6bb71f9f66b975750c9215acaf6174157798da35bbc0a3d776bd"
STIM_SHA_BY_KEY = {("S", 15): STIM_SHA256, ("e5", 15): STIM_E5_SHA256, ("S", 28): STIM_TMR_SHA256, ("S", 14): STIM_TC2_SHA256}
CLK_MHZ = 100


def one(b: Board, words, where, rec: dict, udp=None, third=None, lat=S.LATENCY, tmrd=False, iterations=13) -> list:
    """third: (start, count) of the E5 third run, or None (S only).  tmrd: TMR-D build --
    PING magic CSET, and TMR_STAT after every run must read flags=0, dis=0, obs=n_valid."""
    fails = []
    ping = b.ping()
    rec["ping"] = ping
    if ping["magic"] != ("CSET" if tmrd else "CSEU") or ping["iterations"] != iterations or ping["out_width"] != 12 or ping["latency"] != lat             or ping["clk_mhz"] != CLK_MHZ:
        fails.append("ping parameters %s" % ping)
    t = time.monotonic()
    b.load_stim(words)
    rec["load_s"] = time.monotonic() - t
    crc = b.crc_stim(0, len(words))
    rec["stim_crc"] = "%08x" % crc
    if crc != P.crc_words16(words):
        fails.append("stimulus CRC %08x != %08x" % (crc, P.crc_words16(words)))
    n_s = third[0] if third else len(words)          # S's image: the m = 1 run covers S only
    n_all = sum(1 for w in words[:n_s] if (w >> 12) & 1)
    a0, c0 = where["ascending"]
    s_all = b.run(0, n_s, 0, 1, (lat + 8))
    if tmrd:
        rec["tmr_stat_m1"] = b.tmr_stat()
    s_slow = b.run(a0, c0, n_all, S.SLOW_M, (lat + 8))
    if tmrd:
        rec["tmr_stat_m3"] = b.tmr_stat()
    rec["summary_m1"], rec["summary_m3"] = s_all, s_slow
    n_slow = sum(1 for w in words[a0:a0 + c0] if (w >> 12) & 1)
    n_new = 0
    if third:
        t0, tc = third
        n_new = sum(1 for w in words[t0:t0 + tc] if (w >> 12) & 1)
        s_new = b.run(t0, tc, n_all + n_slow, 1, (lat + 8))
        rec["summary_new"] = s_new
        if tmrd:
            rec["tmr_stat_new"] = b.tmr_stat()
    if tmrd:
        for tag, nv in (("m1", n_all), ("m3", n_slow), ("new", n_new)):
            ts = rec.get("tmr_stat_%s" % tag)
            if ts is None:
                continue
            if ts["flags"] != 0 or ts["dis_cycles"] != 0 or ts["obs_cycles"] != nv:
                fails.append("tmr_stat_%s %s (want flags=0 dis=0 obs=%d)" % (tag, ts, nv))
    t = time.monotonic()
    raw = b.read_out_raw(0, n_all + n_slow + n_new)
    rec["read_s"] = time.monotonic() - t
    rec["out_sha256"] = hashlib.sha256(raw).hexdigest()
    if udp is not None:
        # UDP read-back of the same range (task 20261109-lab-udp1 §1.5): byte-for-byte
        # comparison with RD_OUT is part of the acceptance check
        from cseu import udp as U
        mac, ip = udp
        tag = (0xC000 + rec.get("i", 0)) & 0xFFFF
        t = time.monotonic()
        uraw, ustats = U.udp_read_out(b, 0, len(raw) // 4, tag, mac, ip)
        rec["udp_s"] = time.monotonic() - t
        rec["udp"] = ustats
        rec["udp_equal"] = (uraw == raw)
        rec["udp_sha256"] = hashlib.sha256(uraw).hexdigest()
        if uraw != raw:
            fails.append("UDP read-back differs from RD_OUT (%d vs %d bytes)" % (len(uraw), len(raw)))
    outs = P.parse_out_words(raw)
    exp = [("m1", outs[:n_all], S.expected_outputs(words, 0, n_s), S.expected_stamps(words, 0, n_s, lat), s_all),
           ("m3", outs[n_all:n_all + n_slow], S.expected_outputs(words, a0, c0), S.expected_stamps(words, a0, c0, lat),
            s_slow)]
    if third:
        exp.append(("new", outs[n_all + n_slow:], S.expected_outputs(words, t0, tc), S.expected_stamps(words, t0, tc, lat),
                    s_new))
    rw = list(struct.unpack("<%dI" % (len(raw) // 4), raw))
    for name, got, ev, es, s in exp:
        bad_v = [i for i, ((_st, v), e) in enumerate(zip(got, ev)) if v != e]
        bad_s = [i for i, ((st, _v), e) in enumerate(zip(got, es)) if st != (e & 0xFFFFF)]
        rec["%s_value_mismatch" % name] = len(bad_v)
        rec["%s_stamp_mismatch" % name] = len(bad_s)
        if len(got) != len(ev) or bad_v or bad_s:
            fails.append("%s: %d outputs, %d value and %d stamp mismatches" % (name, len(got), len(bad_v), len(bad_s)))
        if s["n_in"] != len(ev) or s["n_out"] != len(ev) or s["mismatch"] or s["lat_err"] or s["underflow"] \
                or s["fifo_ovf"] or s["out_ovf"]:
            fails.append("%s: on-chip summary %s" % (name, s))
    if P.crc_out_words(rw[:n_all]) != int(s_all["crc"], 16) \
            or P.crc_out_words(rw[n_all:n_all + n_slow]) != int(s_slow["crc"], 16):
        fails.append("output CRC differs between board and host")
    if third and P.crc_out_words(rw[n_all + n_slow:]) != int(s_new["crc"], 16):
        fails.append("output CRC of the third run differs between board and host")
    rep = b.sem("S", 2000)
    rec["sem_S"] = rep.payload.decode("ascii", "replace")
    rec["status"] = rep.status()
    if rec["status"]["uncorrectable"]:
        fails.append("SEM uncorrectable flag set")
    rec["raw_words"] = raw
    return fails


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", required=True)
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--expect-usr", required=True, help="USR_ACCESS of the build, 8 hex digits")
    ap.add_argument("--expect-dna", default="", help="DNA_PORT value of the board (15 hex digits), empty: record only")
    ap.add_argument("--out", required=True)
    ap.add_argument("--repeat", type=int, default=1)
    ap.add_argument("--udp", default="", metavar="IFACE",
                    help="also read the outputs back over UDP via this interface and "
                         "byte-compare with RD_OUT (task 20261109-lab-udp1)")
    ap.add_argument("--image", choices=("S", "e5"), default="S",
                    help="S: the frozen set S (default); e5: S plus the four new sequences as a third run")
    ap.add_argument("--latency", type=int, default=S.LATENCY,
                    help="DUT pipeline latency in ce clocks (default 15 = C1; TMR build = 28)")
    ap.add_argument("--iterations", type=int, default=13,
                    help="expected PING iteration count (default 13; TMR12 builds = 12)")
    ap.add_argument("--golden-file", default="model/golden/c1_expected.hex")
    ap.add_argument("--expect-golden-sha256", default=GOLDEN_SHA256)
    ap.add_argument("--tmrd", action="store_true",
                    help="TMR-D diagnostic build: expect PING magic CSET and require "
                         "TMR_STAT flags=0 dis=0 obs=n_valid after every run")
    a = ap.parse_args(argv)
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    third = None
    if a.image == "e5":
        words, where, third = S.layout_e5(lat=a.latency)
    else:
        words, where = S.layout(lat=a.latency)
    golden_sha = hashlib.sha256((S.ROOT / a.golden_file).read_bytes()).hexdigest()
    os.environ["CSEU_GOLDEN_FILE"] = a.golden_file
    stim_sha = hashlib.sha256("".join("%04x\n" % w for w in words).encode("ascii")).hexdigest()
    want_stim = STIM_SHA_BY_KEY.get((a.image, a.latency))
    if golden_sha != a.expect_golden_sha256 or (want_stim is not None and stim_sha != want_stim):
        print("HEALTH FAIL frozen inputs differ: golden %s stim %s (want %s)"
              % (golden_sha, stim_sha, want_stim))
        return 2
    try:
        import serial
        versions = {"python": sys.version.split()[0], "pyserial": serial.__version__}
    except ImportError:
        versions = {"python": sys.version.split()[0], "pyserial": None}
    udp_addrs = None
    if a.udp:
        from cseu import udp as U
        mac, ip = U.iface_addrs(a.udp)
        udp_addrs = (mac, ip)
        print("UDP read-back via %s: mac=%s ip=%s" % (
            a.udp, mac.hex(":"), ".".join(str(x) for x in ip)), flush=True)
    log = []
    b = Board(a.port, a.baud, log=log.append)
    all_ok = True
    try:
        for i in range(a.repeat):
            rec = {"i": i, "ts": datetime.now(timezone.utc).isoformat(timespec="seconds"),
                   "stim_words": len(words), "stim_sha256": stim_sha, "golden_sha256": golden_sha,
                   "versions": versions, "image": a.image, "latency": a.latency}
            if udp_addrs is not None:
                rec["udp_iface"] = a.udp
            fails = one(b, words, where, rec, udp_addrs, third, a.latency, a.tmrd, a.iterations)
            if rec["ping"]["usr_access"] != a.expect_usr.lower():
                fails.append("USR_ACCESS %s != %s" % (rec["ping"]["usr_access"], a.expect_usr))
            if a.expect_dna and rec["ping"]["dna"] != a.expect_dna.lower():
                fails.append("DNA %s != %s" % (rec["ping"]["dna"], a.expect_dna))
            raw = rec.pop("raw_words")
            with gzip.open(out / ("health_%d_out.bin.gz" % i), "wb") as f:
                f.write(raw)
            rec["fails"] = fails
            (out / ("health_%d.json" % i)).write_text(json.dumps(rec, indent=1), encoding="utf-8")
            print("HEALTH %d %s usr=%s dna=%s m1=%s m3=%s%s load=%.1fs read=%.1fs %s" % (
                i, "PASS" if not fails else "FAIL", rec["ping"]["usr_access"], rec["ping"]["dna"],
                rec["summary_m1"]["crc"], rec["summary_m3"]["crc"],
                " new=%s" % rec["summary_new"]["crc"] if third else "", rec["load_s"], rec["read_s"],
                "; ".join(fails)), flush=True)
            all_ok = all_ok and not fails
    finally:
        b.close()
        (out / "health_xfer_log.json").write_text(json.dumps(log), encoding="utf-8")
    print("HEALTH %s" % ("PASS" if all_ok else "FAIL"))
    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())

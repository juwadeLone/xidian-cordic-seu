#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Board health check for multi-mode CORDIC builds (Unp / TMR-D / RSR).

Optionally programs the FPGA via volatile JTAG ONLY (never touches flash), verifies PING USR_ACCESS,
uploads stimulus image + CRC check, configures UDP, runs full stream at m=1 (comparing UDP byte-for-byte
with UART RD_OUT on a full run!) and m=3 slice, and checks 100% bit-exact agreement with REF[12]
(and REF[13] for RSR rsr_en=0).
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import modes_board_lib as L  # noqa: E402


def run_health(arch: str, mode: str, usr_hex: str, port: str, udp_iface: str,
               out_dir: Path, bit_path: Path | None = None, check_uart_eq: bool = True,
               stim_dir: Path | None = None, legacy_bit15: bool = False) -> dict:
    out_dir.mkdir(parents=True, exist_ok=True)
    if bit_path is not None:
        L.reprogram_volatile(bit_path, out_dir / "program.log")

    lat_tag = "lat15" if arch == "rsr" else "lat14"
    drain = L.DRAIN_LAT15 if arch == "rsr" else L.DRAIN_LAT14
    sr = L.ModeStimRef(mode, lat_tag, stim_dir=stim_dir, legacy_bit15=legacy_bit15)
    fb = L.FastModeBoard(port, udp_iface, rsr=(arch == "rsr"))
    res = {"arch": arch, "mode": mode, "utc": L.utc_now(), "expect_usr": usr_hex.lower()}
    try:
        ping = fb.b.ping()
        res["ping"] = ping
        got_usr = str(ping["usr_access"]).lower()
        if got_usr != usr_hex.lower():
            raise L.StopCampaign(f"USR_ACCESS mismatch got={got_usr} expect={usr_hex.lower()}")

        st = fb.ensure_obs_clean()
        res["sem_status"] = L.state_text(st)
        fb.configure_net()
        res["stim_crc"] = f"0x{fb.load_stim_verified(sr.words):08x}"

        if arch == "rsr":
            # 1) H_en0: rsr_en=0 -> REF[13], check UDP == UART and the full CR health checklist
            h0 = fb.rsr_health(sr, n_act=13, en=False, dwell=16, check_uart_eq=check_uart_eq)
            res["H_en0"] = h0
            if not h0["ok"]:
                raise L.StopCampaign(f"RSR H_en0 FAIL: reasons={h0['reasons']} eval={h0['eval']} stat={h0['stat']}")

            # 2) H_en1: rsr_en=1, dwell=16 -> REF[12], same CR checklist
            h1 = fb.rsr_health(sr, n_act=12, en=True, dwell=16, check_uart_eq=False)
            res["H_en1"] = h1
            if not h1["ok"]:
                raise L.StopCampaign(f"RSR H_en1 FAIL: reasons={h1['reasons']} eval={h1['eval']} stat={h1['stat']}")
        else:
            s0 = fb.b.run(0, sr.n_slots, 0, 1, drain)
            raw0, u0 = fb.read_out(s0["out_words"], both=check_uart_eq)
            e0 = sr.eval_static_run(raw0, s0)
            res["H_m1"] = {"summary": s0, "udp": u0, "eval": e0}
            if not e0["ok"]:
                raise L.StopCampaign(f"{arch} H_m1 FAIL: {e0}")
            if check_uart_eq and not u0.get("udp_equal_uart", True):
                raise L.StopCampaign(f"{arch} H_m1 UDP != UART")
            if arch == "tmrd":
                ts0 = fb.b.tmr_stat()
                res["H_m1"]["tmr_stat"] = ts0
                if ts0["flags"] != 0 or ts0["dis_cycles"] != 0 or ts0["obs_cycles"] != sr.n_valid:
                    raise L.StopCampaign(f"TMR-D H_m1 obs FAIL: {ts0}")

            s3 = fb.b.run(0, 4096, 0, 3, drain)
            raw3, u3 = fb.read_out(s3["out_words"], both=False)
            e3 = sr.eval_static_run(raw3, s3, n_slots_override=4096)
            res["H_m3"] = {"summary": s3, "udp": u3, "eval": e3}
            if not e3["ok"]:
                raise L.StopCampaign(f"{arch} H_m3 FAIL: {e3}")
            if arch == "tmrd":
                ts3 = fb.b.tmr_stat()
                res["H_m3"]["tmr_stat"] = ts3
                if ts3["flags"] != 0 or ts3["dis_cycles"] != 0 or ts3["obs_cycles"] != e3["n_expected"]:
                    raise L.StopCampaign(f"TMR-D H_m3 obs FAIL: {ts3}")

        res["ok"] = True
    finally:
        fb.close()

    (out_dir / f"health_{arch}_{mode.lower()}.json").write_text(json.dumps(res, indent=2) + "\n", encoding="utf-8")
    print(f"HEALTH {arch} {mode} PASS usr={usr_hex} n_valid={sr.n_valid} ok=True")
    return res


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--arch", required=True, choices=("unp", "tmrd", "rsr"))
    ap.add_argument("--mode", required=True)
    ap.add_argument("--usr", required=True)
    ap.add_argument("--port", default="/dev/ttyACM0")
    ap.add_argument("--udp-iface", default="enp4s0")
    ap.add_argument("--bit", default="")
    ap.add_argument("--out", required=True)
    ap.add_argument("--stim-dir", default="")
    ap.add_argument("--legacy-bit15", action="store_true")
    ap.add_argument("--no-uart-eq", action="store_true")
    a = ap.parse_args()
    run_health(
        a.arch, a.mode, a.usr, a.port, a.udp_iface, Path(a.out),
        bit_path=Path(a.bit) if a.bit else None,
        check_uart_eq=not a.no_uart_eq,
        stim_dir=Path(a.stim_dir) if a.stim_dir else None,
        legacy_bit15=a.legacy_bit15,
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())

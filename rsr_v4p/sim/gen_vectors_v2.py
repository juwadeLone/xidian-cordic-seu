"""Generate clock-exact verification vectors for cordic_sin_rsr_v4p_v2.sv."""
from __future__ import annotations

import os
import sys
from pathlib import Path

ROOT = Path("/home/xdu/JuWade_research/cordic_error/rsr_v4p")
sys.path.insert(0, str(ROOT / "model"))
import rsr4p_v2_ref as m  # noqa: E402

OUT_DIR = ROOT / "sim" / "vectors_v2"
OUT_DIR.mkdir(parents=True, exist_ok=True)


def write_ref_tables():
    for n in (10, 11, 12, 13):
        with open(OUT_DIR / f"ref_{n}.hex", "w") as f:
            for v in m.REF[n]:
                f.write(f"{v & 0xFFF:03x}\n")


def dump_scenario(name: str, steps, en=1, dwell=4):
    dut = m.Rsr4Pv2(r_max=2, stop_at_rmax=0, flush=16, drain=16, sweeps=1, ndec=2, dwell_fixed=0)
    with open(OUT_DIR / f"{name}.vec", "w") as f:
        for (ce, iv, ph, fl, fm, clr) in steps:
            rdy_pre = dut.ready(en)
            v, y = dut.step(iv, ph, en=en, dwell=dwell, clear=clr, force_load=fl, force_mask=fm, ce=ce)
            mis_any = 1 if (dut.mis_out_r or dut.mis_ap_r or dut.mis_ac_r or dut.mis_top_r) else 0
            f.write(
                f"{ce} {iv} {ph:03x} {fl} {fm:04x} {clr} "
                f"{rdy_pre} {v} {y & 0xFFF:03x} {dut.mask:04x} {dut.p:x} {dut.c_r:x} "
                f"{dut.roving} {dut.alarm} {dut.alarm_why:x} {dut.coll} {mis_any}\n"
            )


def main():
    write_ref_tables()

    # 1. Clean roving full sweep (en=1, dwell=2 -> dwell_v=32 cycles per pos -> ~1500 cycles covers full 0..11..0)
    s1 = [(1, 1, (k * 17 + 3) & 0xFFF, 0, 0, 0) for k in range(2500)]
    dump_scenario("clean_roving", s1, en=1, dwell=2)

    # 2. Static 13-stage mode (en=0)
    s2 = [(1, 1 if (k % 3 != 0) else 0, (k * 31) & 0xFFF, 0, 0, 0) for k in range(600)]
    dump_scenario("static_en0", s2, en=0, dwell=2)

    # 3. force_load corner cases + clear + ce throttling
    s3 = []
    # 0 masked -> force_mask=0x1800 (12,11 masked) -> 0x0003 (0,1 masked) -> 0x1001 (12,0 masked) -> 0x0150 (3 masked, roving stops) -> clear
    masks = [0x0000, 0x1800, 0x0003, 0x1001, 0x0150]
    k = 0
    for fm in masks:
        s3.append((1, 0, 0, 1, fm, 0))
        for j in range(320):
            ce = 1 if (j % 3 != 1) else 0
            iv = 1 if (j % 5 != 0) else 0
            s3.append((ce, iv, (k * 23 + 7) & 0xFFF, 0, 0, 0))
            k += 1
    s3.append((1, 0, 0, 0, 0, 1))
    for j in range(300):
        s3.append((1, 1, (k * 13) & 0xFFF, 0, 0, 0))
        k += 1
    dump_scenario("forceload_ce", s3, en=1, dwell=2)
    print(f"Generated vectors_v2 in {OUT_DIR}")


if __name__ == "__main__":
    main()

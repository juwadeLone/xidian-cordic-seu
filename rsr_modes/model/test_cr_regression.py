"""P1 gate 'regression' (scheme section 4 P1): mode CR of rsr_modes_ref against the v4p archive.

  1. REF[13..10] of CR equal rsr_v4p/sim/vectors_v2/ref_13.hex .. ref_10.hex word for word; REF[8..13] equal the
     v2 model's REF.
  2. The three clock-exact scenarios rsr_v4p/sim/vectors_v2/{clean_roving,static_en0,forceload_ce}.vec (written
     by rsr4p_v2_ref via gen_vectors_v2.py) replay with identical outputs and controller state on every line.
  3. Random clock-for-clock comparison with rsr4p_v2_ref.Rsr4Pv2 (CR): stimulus with ce throttling, valid gaps,
     en toggling, force loads and clears; every cycle compares valid, output, mask, pos, c, roving, alarm,
     alarm_why, coll and the four mis registers.
  4. The 12 self-test faults of rsr4p_v2_ref (f_in01_st8 .. f_two_seq) give the same final mask, roving, alarm,
     alarm_why, n_act and tail-error count in both models (P1 requirement 1 of the P0 reply).

The v2 model imports cordic.spec from a host path; this script puts <repo>/model and <repo>/rsr_v4p/model on
sys.path first (repo = two levels above this file).  Usage: python -I -B test_cr_regression.py [random_cycles]
Last line: CR_REGRESSION PASS | FAIL <n>.
"""
from __future__ import annotations

import random
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(REPO / "rsr_v4p" / "model"))
sys.path.insert(0, str(REPO / "model"))
import rsr4p_v2_ref as v2  # noqa: E402
import rsr_modes_ref as m  # noqa: E402

VEC = REPO / "rsr_v4p" / "sim" / "vectors_v2"
fails = []


def check(name, ok, detail=""):
    print("  [%s] %s %s" % ("PASS" if ok else "FAIL", name, detail))
    if not ok:
        fails.append(name)


def ref_tables():
    for n in range(8, 14):
        mine = [m.ref_point("CR", (0, 0, c), n)[0] for c in range(4096)]
        check("REF[%d] == v2 REF" % n, mine == v2.REF[n])
        if n >= 10:
            hexv = [int(l, 16) for l in (VEC / ("ref_%d.hex" % n)).read_text().split()]
            check("REF[%d] == ref_%d.hex" % (n, n), [v & 0xFFF for v in mine] == hexv, "(%d words)" % len(hexv))


def scenarios():
    for name, en, dwell in (("clean_roving", 1, 2), ("static_en0", 0, 2), ("forceload_ce", 1, 2)):
        dut = m.RsrModes("CR", r_max=2, stop_at_rmax=0, flush=16, drain=16, sweeps=1, ndec=2, dwell_fixed=0)
        bad = 0
        lines = (VEC / (name + ".vec")).read_text().splitlines()
        for ln in lines:
            f = ln.split()
            ce, iv, ph, fl, fm, clr = int(f[0]), int(f[1]), int(f[2], 16), int(f[3]), int(f[4], 16), int(f[5])
            rdy_pre = dut.ready(en)
            v, y = dut.step(iv, (0, 0, ph), en=en, dwell=dwell, clear=clr, force_load=fl, force_mask=fm, ce=ce)
            mis_any = 1 if (dut.mis_out_r or dut.mis_ap_r or dut.mis_ac_r or dut.mis_top_r) else 0
            got = ("%d %d %03x %04x %x %x %d %d %x %d %d" % (rdy_pre, v, y[0] & 0xFFF, dut.mask, dut.p, dut.c_r,
                                                           dut.roving, dut.alarm, dut.alarm_why, dut.coll, mis_any))
            if got.split() != f[6:]:
                bad += 1
        check("scenario %s" % name, bad == 0, "(%d lines, %d differ)" % (len(lines), bad))


def state(d):
    return (d.valid_q, d.mask, d.p, d.c_r, d.roving, d.alarm, d.alarm_why, d.coll,
            d.mis_out_r, d.mis_ap_r, d.mis_ac_r, d.mis_top_r)


def random_lockstep(cycles):
    rng = random.Random(20261205)
    a = v2.Rsr4Pv2(dwell_fixed=0)
    b = m.RsrModes("CR", dwell_fixed=0)
    bad = 0
    first = None
    en = 1
    for t in range(cycles):
        if rng.random() < 0.0005:
            en ^= 1
        ce = 0 if rng.random() < 0.15 else 1
        iv = 0 if rng.random() < 0.1 else 1
        ph = rng.randrange(4096)
        fl = 1 if rng.random() < 0.0008 else 0
        fm = 0
        if fl:
            k = rng.choice((0, 1, 1, 2, 2, 3))
            for s in rng.sample(range(13), k):
                fm |= 1 << s
        clr = 1 if rng.random() < 0.0003 else 0
        dw = 2
        va, ya = a.step(iv, ph, en=en, dwell=dw, clear=clr, force_load=fl, force_mask=fm, ce=ce)
        vb, yb = b.step(iv, (0, 0, ph), en=en, dwell=dw, clear=clr, force_load=fl, force_mask=fm, ce=ce)
        sa_, sb_ = state(a) + (ya,), state(b) + (yb[0],)
        if sa_ != sb_ or a.ready(en) != b.ready(en):
            bad += 1
            if first is None:
                first = (t, sa_, sb_)
    check("random lockstep vs Rsr4Pv2 (%d cycles, seed 20261205)" % cycles, bad == 0,
          "(%d cycles differ; first %s)" % (bad, first) if bad else "")


def selftests():
    """Run the v2 self-test fault functions in both models; compare outcomes."""
    src = (REPO / "rsr_v4p" / "model" / "rsr4p_v2_ref.py").read_text(encoding="utf-8")
    # the fault functions are nested in v2._run_fault_self_tests; rebuild them from rsr_modes test library
    import faults_v2 as fv  # noqa: E402  (same bodies, see faults_v2.py)
    assert "def f_two_seq" in src
    for name, mk, cycles, _em, _ea in fv.CASES:
        outs = []
        for which in ("v2", "modes"):
            dut = v2.Rsr4Pv2(dwell_fixed=0) if which == "v2" else m.RsrModes("CR", dwell_fixed=0)
            fn = mk()
            res, codes = [], []
            c = 0
            for _ in range(cycles):
                rdy = dut.ready(1)
                if which == "v2":
                    v, y = dut.step(1, c, en=1, dwell=4, fault_fn=fn)
                else:
                    v, yy = dut.step(1, (0, 0, c), en=1, dwell=4, fault_fn=fn)
                    y = yy[0]
                if rdy:
                    codes.append(c)
                    c = (c + 17) & 0xFFF
                if v:
                    res.append(y)
            n_act = 13 - v2.popc(dut.mask) - (1 if dut.roving else 0)
            tail_n = min(4096, len(res))
            bad = sum(1 for code, val in zip(codes[len(res) - tail_n:len(res)], res[-tail_n:])
                      if val != v2.REF[n_act][code])
            outs.append((dut.mask, dut.roving, dut.alarm, dut.alarm_why, n_act, bad))
        check("self-test %-44s" % name, outs[0] == outs[1],
              "v2 mask=%04x rov=%d alm=%d why=%d n_act=%d bad=%d | modes mask=%04x rov=%d alm=%d why=%d n_act=%d bad=%d"
              % (outs[0] + outs[1]))


def main():
    cycles = int(sys.argv[1]) if len(sys.argv) > 1 else 200000
    print("1. reference tables"); ref_tables()
    print("2. clock-exact scenarios"); scenarios()
    print("3. random lockstep"); random_lockstep(cycles)
    print("4. v2 self-tests in both models"); selftests()
    print("CR_REGRESSION %s" % ("PASS" if not fails else "FAIL %d: %s" % (len(fails), ", ".join(fails))))
    return 0 if not fails else 1


if __name__ == "__main__":
    sys.exit(main())

"""Comprehensive verification & fault-sweep suite for RSR-v4P reference model."""
import random
from collections import Counter
from itertools import combinations
from multiprocessing import Pool
from rsr4p_ref import Rsr4P, REF, NST, popc


def gen_codes(n, seed=42):
    rng = random.Random(seed)
    return [rng.randrange(4096) for _ in range(n)]


CODES_SINGLE = gen_codes(2400, seed=7)
CODES_DOUBLE = gen_codes(3600, seed=13)


def run_stream(m, codes, flush_tail=32):
    outs = []
    idx = 0
    total_clks = 0
    while idx < len(codes):
        launch, (ov, osin, ocode) = m.step(1, codes[idx])
        if ov:
            outs.append((total_clks, ocode, osin))
        if launch:
            idx += 1
        total_clks += 1
    for _ in range(flush_tail):
        _, (ov, osin, ocode) = m.step(0, 0)
        if ov:
            outs.append((total_clks, ocode, osin))
        total_clks += 1
    return outs


def eval_one(args):
    faults, stop_at_rmax, dwell, is_double = args
    codes = CODES_DOUBLE if is_double else CODES_SINGLE
    n_tail = 300
    m = Rsr4P(R_MAX=2, stop_at_rmax=stop_at_rmax, dwell=dwell, faults=faults)
    outs = run_stream(m, codes)
    nact = NST - popc(m.mask) - (1 if m.rov else 0)
    tail = outs[-n_tail:] if len(outs) >= n_tail else outs
    wrong = sum(1 for _, c, s in tail if (c is None) or (s != REF[nact][c]))
    missing = len(outs) != len(codes)
    tail_short = len(outs) < n_tail
    if wrong > 0 or tail_short:
        return (faults, "F_alarm" if m.alarm else "F_silent", m.mask, m.alarm_why, wrong, missing)
    if m.alarm:
        return (faults, "A", m.mask, m.alarm_why, 0, missing)
    if m.mask != 0:
        return (faults, "T", m.mask, 0, 0, missing)
    return (faults, "N", 0, 0, 0, missing)


def test_health_and_masks():
    codes = gen_codes(1200, seed=1)
    for stop_at_rmax in (False, True):
        m = Rsr4P(R_MAX=2, stop_at_rmax=stop_at_rmax, dwell=16)
        outs = run_stream(m, codes)
        assert len(outs) == len(codes), f"dropped/extra outputs: {len(outs)} vs {len(codes)}"
        for _, c, s in outs:
            assert s == REF[12][c], f"health mismatch code={c} got={s} exp={REF[12][c]}"
        assert m.n_mis == 0 and not m.events, f"unexpected mismatch/events in health: {m.n_mis} {m.events}"
    print("[PASS] Health check (NOPT=4 & NOPT=3): 1200 samples, 0 mismatches, exact REF[12]")

    # Exhaustive single-stage (13), all 2-stage (78), and 3-stage masks (including adjacent triples)
    short = gen_codes(160, seed=2)
    # 1-stage masks
    for j in range(NST):
        m = Rsr4P(R_MAX=2, stop_at_rmax=False, dwell=12)
        m.force_mask(1 << j)
        outs = run_stream(m, short)
        assert len(outs) == len(short)
        for _, c, s in outs:
            assert s == REF[11][c], f"mask 1<<{j} mismatch"
        assert m.n_mis == 0
    # All 78 2-stage masks
    for a, b in combinations(range(NST), 2):
        m = Rsr4P(R_MAX=2, stop_at_rmax=False, dwell=12)
        m.force_mask((1 << a) | (1 << b))
        outs = run_stream(m, short)
        assert len(outs) == len(short)
        for _, c, s in outs:
            assert s == REF[10][c], f"mask ({a},{b}) mismatch"
        assert m.n_mis == 0
    # Adjacent & random 3-stage masks (roving stops -> 10 active stages -> REF[10])
    triples = [(0, 1, 2), (4, 5, 6), (10, 11, 12), (0, 6, 12), (1, 2, 12), (0, 11, 12)]
    for t in triples:
        msk = (1 << t[0]) | (1 << t[1]) | (1 << t[2])
        m = Rsr4P(R_MAX=2, stop_at_rmax=False, dwell=12)
        m.force_mask(msk)
        outs = run_stream(m, short)
        assert len(outs) == len(short)
        for _, c, s in outs:
            assert s == REF[10][c], f"mask {t} mismatch"
        assert m.n_mis == 0 and not m.rov
    print("[PASS] Mask check: 13 single + 78 double + 6 triple masks -> 100% exact REF & 0 mismatches")


def eval_faults(faults, stop_at_rmax=False, dwell=16, n_run=5500, n_tail=400, seed=7):
    """Run faulted model and classify tail outcome:
       N (no action, tail clean), T (recovered, tail clean, !alarm),
       A (alarm, tail clean), F_alarm (alarm, tail wrong), F_silent (!alarm, tail wrong).
    """
    codes = gen_codes(n_run, seed=seed)
    m = Rsr4P(R_MAX=2, stop_at_rmax=stop_at_rmax, dwell=dwell, faults=faults)
    outs = run_stream(m, codes)
    # Expected precision at end
    nact = NST - popc(m.mask) - (1 if m.rov else 0)
    tail = outs[-n_tail:] if len(outs) >= n_tail else outs
    # Check count & tail exact match against REF[nact]
    wrong = sum(1 for _, c, s in tail if s != REF[nact][c])
    missing = len(outs) != len(codes)
    # Check whether tail has missing valid (e.g. stuck-0 valid)
    tail_short = len(outs) < n_tail
    if wrong > 0 or tail_short:
        return ("F_alarm" if m.alarm else "F_silent"), m.mask, m.alarm_why, wrong, missing
    if m.alarm:
        return "A", m.mask, m.alarm_why, 0, missing
    if m.mask != 0:
        return "T", m.mask, 0, 0, missing
    return "N", 0, 0, 0, missing


def run_single_fault_sweep():
    print("\n=== Single-Fault Sweep (RSR-v4P, R_MAX=2, NOPT=4) ===")
    # Test representative bits across ALL 13 stages and ALL fault classes!
    classes = {}
    # 1. add: x/y/z MSBs and mid bits, both stuck-0 and stuck-1
    classes["add"] = [
        ("add", j, fld, bit, val)
        for j in range(NST)
        for fld, bits in [("x", [0, 6, 12, 18]), ("y", [0, 6, 12, 18]), ("z", [0, 8, 17])]
        for bit in bits for val in (0, 1)
    ]
    # 2. opt: k = 0, 1, 2
    classes["opt"] = [
        ("opt", j, k, fld, bit, val)
        for j in range(1, NST)
        for k in range(min(3, j + 1))
        for fld, bit in [("x", 14), ("y", 14), ("z", 16)]
        for val in (0, 1)
    ]
    # 3. reg: x, y, z, neg, v
    classes["reg_xyz"] = [
        ("reg", j, fld, bit, val)
        for j in range(NST)
        for fld, bits in [("x", [4, 15]), ("y", [4, 15]), ("z", [6, 17])]
        for bit in bits for val in (0, 1)
    ]
    classes["reg_neg_v"] = [
        ("reg", j, fld, 0, val)
        for j in range(NST)
        for fld in ("neg", "v") for val in (0, 1)
    ]
    # 4. trunk (R[j+1] wire leaving st[j] -> covered by doorstep sq[j]!)
    classes["trunk"] = [
        ("trunk", j, fld, bit, val)
        for j in range(NST)
        for fld, bit in [("x", 15), ("y", 15), ("z", 17), ("neg", 0), ("v", 0)]
        for val in (0, 1)
    ]
    # 5. private inmux branches sel=0, 1, 2
    classes["inmux_sel0"] = [
        ("inmux", j, 0, fld, bit, val)
        for j in range(1, NST)
        for fld, bit in [("x", 15), ("y", 15), ("z", 17), ("neg", 0)]
        for val in (0, 1)
    ]
    classes["inmux_sel1"] = [
        ("inmux", j, 1, fld, bit, val)
        for j in range(1, NST)
        for fld, bit in [("x", 15), ("y", 15), ("z", 17), ("neg", 0)]
        for val in (0, 1)
    ]
    # 6. sq (checking circuit itself)
    classes["sq"] = [
        ("sq", j, bit, val)
        for j in range(NST)
        for bit in (0, 5, 9) for val in (0, 1)
    ]

    with Pool(16) as pool:
        for cname, flist in classes.items():
            res = pool.map(eval_one, [([f], False, 8, False) for f in flist])
            ctr = Counter()
            fails = []
            for faults, lbl, msk, why, wr, miss in res:
                ctr[lbl] += 1
                if lbl.startswith("F"):
                    fails.append((faults[0], lbl, hex(msk), why))
            print(f"  {cname:12s} ({len(flist):3d}): {dict(ctr)}", flush=True)
            for x in fails[:8]:
                print(f"      FAIL: {x}", flush=True)


def eval_seq_double(args):
    """Sequential Phase-B style double fault: inject f1 -> recover -> inject f2 -> recover."""
    f1, f2, stop_at_rmax, dwell = args
    codes1 = CODES_SINGLE
    codes2 = CODES_DOUBLE
    n_tail = 300
    m = Rsr4P(R_MAX=2, stop_at_rmax=stop_at_rmax, dwell=dwell, faults=[f1])
    run_stream(m, codes1)
    # Inject 2nd fault sequentially (keeping mask & state, exactly like board Phase B!)
    m.faults.append(f2)
    outs = run_stream(m, codes2)
    nact = NST - popc(m.mask) - (1 if m.rov else 0)
    tail = outs[-n_tail:] if len(outs) >= n_tail else outs
    wrong = sum(1 for _, c, s in tail if (c is None) or (s != REF[nact][c]))
    tail_short = len(outs) < n_tail
    if wrong > 0 or tail_short:
        return ("F_alarm" if m.alarm else "F_silent", m.mask, m.alarm_why)
    if m.alarm:
        return ("A", m.mask, m.alarm_why)
    return ("T", m.mask, 0)


def run_double_fault_comparison():
    print("\n=== Sequential Double-Fault Comparison (Phase-B style): NOPT=4 vs NOPT=3 ===", flush=True)
    rng = random.Random(2026)
    pairs = []
    # 40 add+add (different stages)
    for _ in range(40):
        a, b = sorted(rng.sample(range(NST), 2))
        pairs.append((("add", a, "y", 15, 1), ("add", b, "y", 15, 0)))
    # 40 (reg) + (opt single-pair)
    for _ in range(40):
        a, b = rng.sample(range(1, NST - 1), 2)
        k = rng.choice([0, 1])
        pairs.append((("reg", a, "y", 14, 1), ("opt", b, k, "y", 15, 0)))
    # 40 (add) + (inmux single-pair sel=0 or sel=1)
    for _ in range(40):
        a, b = rng.sample(range(1, NST - 1), 2)
        sel = rng.choice([0, 1])
        pairs.append((("add", a, "x", 15, 0), ("inmux", b, sel, "y", 15, 1)))

    with Pool(16) as pool:
        for label, stop in [("NOPT=4 (full R_MAX=2 rollback)", False), ("NOPT=3 (stop roving @ 2)    ", True)]:
            res = pool.map(eval_seq_double, [(f1, f2, stop, 8) for f1, f2 in pairs])
            ctr = Counter(r[0] for r in res)
            f_tot = ctr["F_alarm"] + ctr["F_silent"]
            print(f"  {label}: {dict(ctr)}  --> FAIL = {f_tot}/{len(pairs)} ({100*f_tot/len(pairs):.1f}%)", flush=True)


if __name__ == "__main__":
    test_health_and_masks()
    run_single_fault_sweep()
    run_double_fault_comparison()

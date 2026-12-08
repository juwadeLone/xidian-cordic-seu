"""Candidate bits for the injection-table class C (P1 supplement; analysis-session reply to P1 question 3,
2026-12-05): bits of a stage output that are constant at the stage's normal iteration index and change only when
the stage computes a shifted index (roving position below it, ksel > 0).

Definition, per mode, stage j = 0..12, field f in {x, y, z}, bit b (x, y: 19 bits; z: 18 bits):
  1. Normal-index constancy: the bit of the state after iterations 0..j (the value R[j+1] holds at ksel 0) is
     the same value c on every vector of vectors/<mode>_vectors.txt (the input stream of inject_table.py; CR and
     HR: all 4096 codes; other modes: the in-range vector set, DESIGN.md section 4).
  2. Changes under a shifted index: in a fault-free run of the model with exactly the injection-table settings
     (inject_table.run_case: stride-17 stream, 24000 cycles, dwell 4, taps v2), at least one valid cycle in which
     stage j computes iteration j - ksel with ksel > 0 gives R_next[j+1] with that bit != c.
  3. The normal index occurs in that run: at least one valid cycle with ksel 0 (ksel0_valid > 0).
  A bit meeting 1 and 2 is listed; in_class = yes when it also meets 3.  Only in_class rows become class-C cases,
  stuck-at c (the value it holds at the normal index; stuck at 1 - c differs at the normal index as well, an
  ordinary always-active fault, and is not in class C nor, except bit 12, in any other class of the table).
  Rows with in_class = no: the last stage (12) while roving is on always computes iteration 11 (the roving
  position never reaches the top active stage), so its normal index never occurs in the run and stuck at c is
  wrong on every valid cycle -- an ordinary stuck-at, not one that is active only under a shift.
  Shift amounts: a fault-free run only reaches ksel 0 and 1.  Bits that keep the value c at iterations j and j-1
  and change only at j-2 or j-3 (reachable only after a removal) are not screened; for one fault they never take
  effect (outcome clean).  Their count per mode is printed (analytic, from the normal-index states) for the record.
The ksel each stage uses is read by wrapping rsr_modes_ref.stage_op for the screening run only (step() calls it
once per stage in stage order); the model file is not changed.
Extra columns (information, not part of the definition):
  ksel0_diff  valid ksel-0 cycles of the run whose bit != c (expected 0: the run only uses vectors of the file)
  const_full  for CR / HR / CV / LV / HV, whether the bit is also constant over the exhaustive input range of
              accuracy.py (DESIGN.md section 4); LR: z field over all 4096 z codes (in a rotation mode with
              MU = 0 the z path depends on z0 only), x / y fields "na" (2^36 points)
Usage: python -I -B screen_candidates.py <outdir>   writes <outdir>/<mode>_candidates.tsv for the six modes.
Last line: SCREEN_CANDIDATES DONE <per-mode counts>."""
from __future__ import annotations

import sys
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import accuracy as acc  # noqa: E402
import inject_table as it  # noqa: E402
import rsr_modes_ref as m  # noqa: E402

FIELDS = ("x", "y", "z")
WID = {"x": m.XY_W, "y": m.XY_W, "z": m.Z_W}
CYCLES = 24000


def normal_states(mode, xc, yc, zc):
    """numpy: per stage j the (x, y, z) arrays after iterations 0..j (normal index), as accuracy.run."""
    md = m.MODES[mode]
    x, y, z, _ = acc.preprocess(mode, xc, yc, zc)
    res = []
    for i in range(m.NST):
        s, al = md["sig"][i], md["alpha"][i]
        dn = (y >= 0) if md["vec"] else (z < 0)
        ys, xs = y >> s, x >> s
        if md["mu"] == 1:
            xf = np.where(dn, x + ys, x - ys)
        elif md["mu"] == -1:
            xf = np.where(dn, x - ys, x + ys)
        else:
            xf = x
        yf = np.where(dn, y - xs, y + xs)
        zf = np.where(dn, z + al, z - al)
        x, y, z = acc.wrap(xf, m.XY_W), acc.wrap(yf, m.XY_W), acc.wrap(zf, m.Z_W)
        res.append({"x": x, "y": y, "z": z})
    return res


def const_bits(states):
    """{(j, f, b): c} for bits constant over all points."""
    out = {}
    for j, st in enumerate(states):
        for f in FIELDS:
            u = st[f] & ((1 << WID[f]) - 1)
            for b in range(WID[f]):
                bits = (u >> b) & 1
                if bits.min() == bits.max():
                    out[(j, f, b)] = int(bits[0])
    return out


def file_vectors(mode):
    rows = [l.split() for l in (HERE / "vectors" / ("%s_vectors.txt" % mode)).read_text().splitlines()]
    return tuple(np.array([int(r[k], 16) for r in rows], dtype=np.int64) for k in range(3))


def full_domain(mode):
    for md, _label, xc, yc, zc, _o in acc.domains():
        if md == mode:
            return xc, yc, zc
    if mode == "LR":
        c = np.arange(4096, dtype=np.int64)
        return np.zeros_like(c), np.zeros_like(c), c
    return None


def shifted_run(mode, consts):
    """Fault-free run with the injection-table settings; per candidate key: [ksel>0 cycles with bit != c,
    ksel>0 valid cycles, ksel-0 cycles with bit != c, ksel-0 valid cycles]."""
    calls = []
    orig = m.stage_op

    def rec(md, x, y, z, itn):
        calls.append(itn)
        return orig(md, x, y, z, itn)

    cnt = {k: [0, 0, 0, 0] for k in consts}
    byj = {}
    for (j, f, b), c in consts.items():
        byj.setdefault(j, []).append((f, b, c))

    def fault_fn(ctx):
        calls.clear()

        def post_rot(R_next):
            assert len(calls) == m.NST
            for j, lst in byj.items():
                t = R_next[j + 1]
                if not t[4]:
                    continue
                ks = j - calls[j]
                for f, b, c in lst:
                    v = ((t[it.FIDX[f]] & ((1 << WID[f]) - 1)) >> b) & 1
                    e = cnt[(j, f, b)]
                    if ks > 0:
                        e[1] += 1
                        e[0] += v != c
                    else:
                        e[3] += 1
                        e[2] += v != c
        ctx["post_rot"] = post_rot

    m.stage_op = rec
    try:
        it.run_case(mode, it.stream(mode), CYCLES, fault_fn=fault_fn)
    finally:
        m.stage_op = orig
    return cnt


def main():
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    summary = []
    for mode in m.MODE_ORDER:
        consts = const_bits(normal_states(mode, *file_vectors(mode)))
        fd = full_domain(mode)
        cfull = const_bits(normal_states(mode, *fd)) if fd is not None else None
        cnt = shifted_run(mode, consts)
        lines = ["mode\tstage\tfield\tbit\tc\tshift_diff\tshift_valid\tksel0_diff\tksel0_valid\tconst_full\tin_class"]
        n = nx = 0
        for (j, f, b) in sorted(consts, key=lambda k: (k[0], FIELDS.index(k[1]), k[2])):
            e = cnt[(j, f, b)]
            if e[0] == 0:
                continue
            c = consts[(j, f, b)]
            if cfull is None or (mode == "LR" and f != "z"):
                cf = "na"
            else:
                cf = "yes" if cfull.get((j, f, b)) == c else "no"
            inc = "yes" if e[3] > 0 else "no"
            lines.append("%s\t%d\t%s\t%d\t%d\t%d\t%d\t%d\t%d\t%s\t%s" % (mode, j, f, b, c, e[0], e[1], e[2], e[3],
                                                                      cf, inc))
            n += inc == "yes"
            nx += inc == "no"
        (out / ("%s_candidates.tsv" % mode)).write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")
        k0 = sum(1 for k in consts if cnt[k][2])
        st = normal_states(mode, *file_vectors(mode))
        deep = 0
        for (j, f, b), c in consts.items():
            prev = [((st[i][f] & ((1 << WID[f]) - 1)) >> b) & 1 for i in (j - 1, j - 2, j - 3) if i >= 0]
            if prev and (prev[0] == c).all() and any(not (v == c).all() for v in prev[1:]):
                deep += 1
        print("%s constant-at-normal %d, class C %d, listed not in class %d, constant bits with ksel0_diff>0: %d, "
              "constant at j and j-1 changing only at j-2/j-3 (not screened): %d" % (
                  mode, len(consts), n, nx, k0, deep), flush=True)
        summary.append("%s %d" % (mode, n))
    print("SCREEN_CANDIDATES DONE %s" % " ".join(summary))


if __name__ == "__main__":
    main()

"""P1 deliverable 2: test vectors and reference tables REF[n_act] (n_act = 13, 12, 11, 10) for the six modes.

Vector rule (fixed seed 20261205, random.Random, per mode a separate stream seeded with "20261205/<mode>"):
  CR, HR   all 4096 codes of the single input (CR: phase on port z; HR: z), in code order.
  CV, LV, HV (inputs x, y): 4 rounds; in each round every x code of the input range appears once with a y drawn
           uniformly from the y codes allowed for that x, then every y code of the input range appears once with
           an x drawn uniformly from the x codes allowed for that y.  Input ranges (DESIGN.md section 4):
           CV x >= 0, x^2 + y^2 <= 2048^2;  LV 64 <= x <= 2047, |y| <= x;  HV 64 <= x <= 2047, 5|y| <= 4x.
  LR (x, y, z): 4 rounds; in each round, for each axis in (x, y, z), every code of that axis appears once with
           the other two drawn uniformly from all codes (the whole code space is the LR input range).
CR and HR use every code exactly once; in CV, LV, HV and LR every code of every input that the range allows
appears at least 4 times.
Out-of-range set (vectoring modes CV, LV, HV only; for the bit-exact and protocol checks, never for accuracy):
  <mode>OOR: 4096 vectors, x and y drawn uniformly from all 4096 x 4096 code pairs, keeping only pairs outside
  the input range, seed "20261205/<mode>/oor".  (CR, HR, LR have no out-of-range codes.)
Files in <out>/ (default rsr_modes/model/vectors/):
  <mode>_vectors.txt   one vector per line: x y z as 3-digit hex codes (unused ports 000); <mode>OOR_vectors.txt
  <mode>_ref_<n>.hex   one line per vector: o_q0 [o_q1] as 3-digit hex (12-bit two's complement)
  MANIFEST.sha256
Usage: python -I -B gen_vectors.py [out_dir]"""
from __future__ import annotations

import hashlib
import random
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import rsr_modes_ref as m  # noqa: E402

SEED = 20261205
ROUNDS = 4


def in_range(mode, x, y):
    if mode == "CV":
        return x >= 0 and x * x + y * y <= 2048 * 2048
    if mode == "LV":
        return 64 <= x <= 2047 and abs(y) <= x
    if mode == "HV":
        return 64 <= x <= 2047 and 5 * abs(y) <= 4 * x
    raise ValueError(mode)


def vectors(mode):
    rng = random.Random("%d/%s" % (SEED, mode))
    v = []
    if mode in ("CR", "HR"):
        return [(0, 0, c) for c in range(4096)]
    if mode == "LR":
        for _ in range(ROUNDS):
            for ax in range(3):
                for c in range(4096):
                    t = [rng.randrange(4096), rng.randrange(4096), rng.randrange(4096)]
                    t[ax] = c
                    v.append(tuple(t))
        return v
    xs = [x for x in range(-2048, 2048) if any(in_range(mode, x, y) for y in (0,))]
    ys = [y for y in range(-2048, 2048) if any(in_range(mode, x, y) for x in (0, 64, 2047))]
    allowed_y = {x: [y for y in range(-2048, 2048) if in_range(mode, x, y)] for x in xs}
    allowed_x = {y: [x for x in xs if in_range(mode, x, y)] for y in ys}
    for _ in range(ROUNDS):
        for x in xs:
            y = rng.choice(allowed_y[x])
            v.append((x & 0xFFF, y & 0xFFF, 0))
        for y in ys:
            x = rng.choice(allowed_x[y])
            v.append((x & 0xFFF, y & 0xFFF, 0))
    return v


def oor_vectors(mode):
    rng = random.Random("%d/%s/oor" % (SEED, mode))
    v = []
    while len(v) < 4096:
        x, y = rng.randrange(-2048, 2048), rng.randrange(-2048, 2048)
        if not in_range(mode, x, y):
            v.append((x & 0xFFF, y & 0xFFF, 0))
    return v


def main():
    out = Path(sys.argv[1]) if len(sys.argv) > 1 else HERE / "vectors"
    out.mkdir(parents=True, exist_ok=True)
    names = []
    sets = [(mode, mode, vectors(mode)) for mode in m.MODE_ORDER]
    sets += [(mode, mode + "OOR", oor_vectors(mode)) for mode in ("CV", "LV", "HV")]
    for mode, tag, vec in sets:
        p = out / ("%s_vectors.txt" % tag)
        p.write_text("".join("%03x %03x %03x\n" % t for t in vec), encoding="ascii", newline="\n")
        names.append(p.name)
        for n in (13, 12, 11, 10):
            q = out / ("%s_ref_%d.hex" % (tag, n))
            lines = []
            for t in vec:
                o = m.ref_point(mode, t, n)
                lines.append(" ".join("%03x" % (w & 0xFFF) for w in o) + "\n")
            q.write_text("".join(lines), encoding="ascii", newline="\n")
            names.append(q.name)
        print("%s: %d vectors" % (tag, len(vec)))
    man = "".join("%s  %s\n" % (hashlib.sha256((out / nm).read_bytes()).hexdigest(), nm) for nm in sorted(names))
    (out / "MANIFEST.sha256").write_text(man, encoding="ascii", newline="\n")
    print("GEN_VECTORS DONE %d files" % len(names))


if __name__ == "__main__":
    main()

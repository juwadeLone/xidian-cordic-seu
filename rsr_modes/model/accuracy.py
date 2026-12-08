"""P1 deliverable 3: accuracy table -- worst and RMS error (output LSB) of each mode at n = 13, 12, 11, 10
iterations, exhaustive over the input range of DESIGN.md section 4, against double-precision math rounded to
nearest with the same output scale and the same symmetric saturation (+-2047).

The exhaustive sweep uses a numpy copy of the datapath (stage_op / preprocess / out_words of rsr_modes_ref).
Before the sweep, the numpy datapath is checked bit for bit against rsr_modes_ref.ref_point on every vector of
vectors/<mode>_vectors.txt and <mode>OOR_vectors.txt for every n (so the table is the model datapath).
Needs numpy.  Usage: python -I -B accuracy.py [vectors_dir]   Last line: ACCURACY DONE ok | FAIL."""
from __future__ import annotations

import math
import sys
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import rsr_modes_ref as m  # noqa: E402

NS = (13, 12, 11, 10)


def wrap(v, w):
    h = 1 << (w - 1)
    return ((v + h) & ((1 << w) - 1)) - h


def s12(c):
    c = c & 0xFFF
    return np.where(c >= 2048, c - 4096, c)


def preprocess(mode, xc, yc, zc):
    if mode == "CR":
        p = zc & 0xFFF
        q = p >> 10
        zq = np.select([q == 0, q == 1, q == 2], [p, 2048 - p, p - 2048], 4096 - p)
        return np.full_like(p, m.X0_CR), np.zeros_like(p), zq << 6, (q >= 2).astype(np.int64)
    if mode == "HR":
        z = s12(zc)
        return np.full_like(z, m.X0_HR), np.zeros_like(z), z << 5, np.zeros_like(z)
    if mode == "LR":
        return s12(xc) << 6, s12(yc) << 6, s12(zc) << 5, np.zeros_like(xc)
    return s12(xc) << 6, s12(yc) << 6, np.zeros_like(xc), np.zeros_like(xc)


def run(mode, x, y, z, n):
    md = m.MODES[mode]
    for i in range(n):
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
        x, y, z = wrap(xf, m.XY_W), wrap(yf, m.XY_W), wrap(zf, m.Z_W)
    return x, y, z


def outs(mode, x, y, z, f):
    res = []
    for fld, sh in m.MODES[mode]["outs"]:
        v = {"x": x, "y": y, "z": z}[fld]
        r = np.clip((v + (1 << (sh - 1))) >> sh, -m.MAXO, m.MAXO)
        if mode == "CR":
            r = np.where(f == 1, -r, r)
        res.append(r)
    return res


def ref(val, frac):
    return np.clip(np.floor(val * (1 << frac) + 0.5), -m.MAXO, m.MAXO).astype(np.int64)


def crosscheck(vdir):
    ok = True
    for mode, tag in [(md, md) for md in m.MODE_ORDER] + [(md, md + "OOR") for md in ("CV", "LV", "HV")]:
        rows = [l.split() for l in (vdir / ("%s_vectors.txt" % tag)).read_text().splitlines()]
        xc = np.array([int(r[0], 16) for r in rows], dtype=np.int64)
        yc = np.array([int(r[1], 16) for r in rows], dtype=np.int64)
        zc = np.array([int(r[2], 16) for r in rows], dtype=np.int64)
        x0, y0, z0, f = preprocess(mode, xc, yc, zc)
        for n in NS:
            o = outs(mode, *run(mode, x0, y0, z0, n), f)
            got = [" ".join("%03x" % (int(o[k][i]) & 0xFFF) for k in range(len(o))) for i in range(len(rows))]
            want = (vdir / ("%s_ref_%d.hex" % (tag, n))).read_text().splitlines()
            same = got == want
            ok &= same
            print("crosscheck %s n=%d numpy datapath == ref_point on %d vectors: %s" % (tag, n, len(rows), same))
    return ok


def domains():
    """(mode, label, xc, yc, zc, [(output name, index, reference function or None, frac, mask)])"""
    c = np.arange(4096, dtype=np.int64)
    z0 = np.zeros_like(c)
    yield ("CR", "all 4096 codes", z0, z0, c,
           [("sin", 0, lambda xi, yi, zi: m.MAXO / 2048 * np.sin(2 * np.pi * zi / 4096), 11, None)])
    zi = np.arange(-2048, 2048, dtype=np.int64)
    zz = np.zeros_like(zi)
    yield ("HR", "all 4096 codes", zz, zz, zi & 0xFFF,
           [("cosh", 0, lambda a, b, z: np.cosh(z / 2048), 10, None),
            ("sinh", 1, lambda a, b, z: np.sinh(z / 2048), 10, None)])
    X, Y = np.meshgrid(np.arange(0, 2048, dtype=np.int64), np.arange(-2048, 2048, dtype=np.int64), indexing="ij")
    k = X * X + Y * Y <= 2048 * 2048
    xi, yi = X[k], Y[k]
    yield ("CV", "x>=0, x^2+y^2<=1 (angle: r>=1/32)", xi & 0xFFF, yi & 0xFFF, np.zeros_like(xi),
           [("mag", 0, lambda a, b, z: m.K13 * np.hypot(a, b) / 2048, 10, None),
            ("angle", 1, lambda a, b, z: np.arctan2(b, a) / (2 * np.pi), 12, xi * xi + yi * yi >= 64 * 64)])
    X, Y = np.meshgrid(np.arange(64, 2048, dtype=np.int64), np.arange(-2048, 2048, dtype=np.int64), indexing="ij")
    k = np.abs(Y) <= X
    xi, yi = X[k], Y[k]
    yield ("LV", "1/32<=x<1, |y|<=x", xi & 0xFFF, yi & 0xFFF, np.zeros_like(xi),
           [("y/x", 0, lambda a, b, z: b / a, 10, None)])
    k = 5 * np.abs(Y) <= 4 * X
    xi, yi = X[k], Y[k]
    yield ("HV", "1/32<=x<1, |y|<=0.8x", xi & 0xFFF, yi & 0xFFF, np.zeros_like(xi),
           [("mag", 0, lambda a, b, z: m.KH13 * np.sqrt(a * a - b * b) / 2048, 11, None),
            ("artanh", 1, lambda a, b, z: np.arctanh(b / a), 10, None)])


def table():
    print("mode output   range                                points      " +
          "  ".join("n=%d worst/rms" % n for n in NS))
    for mode, label, xc, yc, zc, outsdef in domains():
        x0, y0, z0, f = preprocess(mode, xc, yc, zc)
        xi, yi, zi = s12(xc), s12(yc), s12(zc)
        res = {}
        for n in NS:
            o = outs(mode, *run(mode, x0, y0, z0, n), f)
            for name, idx, fn, frac, msk in outsdef:
                r = ref(fn(xi, yi, zc if mode == "CR" else zi), frac)
                e = np.abs(o[idx] - r)
                if msk is not None:
                    e = e[msk]
                res.setdefault(name, []).append((int(e.max()), float(np.sqrt(np.mean(e.astype(np.float64) ** 2))),
                                                 e.size))
        for name, idx, fn, frac, msk in outsdef:
            cells = "  ".join("%d / %.4f" % (w, r) for w, r, _ in res[name])
            print("%-4s %-8s %-36s %9d   %s" % (mode, name, label, res[name][0][2], cells))
    # LR: every (x, z) code pair, y0 in 7 values (y0 adds a multiple of 64 in Q2.17: only rounding parity and
    # saturation depend on it); RMS over these 7 x 2^24 points
    X, Z = np.meshgrid(np.arange(-2048, 2048, dtype=np.int64), np.arange(-2048, 2048, dtype=np.int64), indexing="ij")
    xi, zi = X.ravel(), Z.ravel()
    agg = {n: [0, 0.0, 0] for n in NS}
    for y0 in (-2048, -2047, -1, 0, 1, 2046, 2047):
        yi = np.full_like(xi, y0)
        x0, yy0, zz0, f = preprocess("LR", xi & 0xFFF, yi & 0xFFF, zi & 0xFFF)
        for n in NS:
            o = outs("LR", *run("LR", x0, yy0, zz0, n), f)
            e = np.abs(o[0] - ref(yi / 2048 + xi * zi / 2048 / 2048, 10))
            agg[n][0] = max(agg[n][0], int(e.max()))
            agg[n][1] += float(np.sum(e.astype(np.float64) ** 2))
            agg[n][2] += e.size
    cells = "  ".join("%d / %.4f" % (agg[n][0], math.sqrt(agg[n][1] / agg[n][2])) for n in NS)
    print("%-4s %-8s %-36s %9d   %s" % ("LR", "y", "all (x,z) x 7 y0 values", agg[13][2], cells))


def main():
    vdir = Path(sys.argv[1]) if len(sys.argv) > 1 else HERE / "vectors"
    ok = crosscheck(vdir)
    table()
    print("numpy %s" % np.__version__)
    print("ACCURACY DONE %s" % ("ok" if ok else "FAIL (crosscheck)"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())

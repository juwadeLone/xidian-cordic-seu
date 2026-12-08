"""P0 error estimate for rsr_modes/DESIGN.md section 4.1 (NOT the P1 model): EXHAUSTIVE over each stated
input domain, datapath only (no RSR wrapper), integer arithmetic as v4 (arithmetic floor shifts, two's
complement wrap, round half up, symmetric saturation to +-2047), against double-precision math rounded to
nearest with the same output scale.  Vectoring modes take x > 0 with no preprocessing (DESIGN.md section 4).
Needs numpy.  Usage: python -I -B est_exhaustive.py"""
import math
import sys

import numpy as np

XY_W, Z_W = 19, 18
MAXO = 2047
SIG_C = list(range(13))
SIG_L = list(range(1, 14))
SIG_H = [1, 2, 3, 4, 4, 5, 6, 7, 8, 9, 10, 11, 12]
ATAN_T = [int(math.floor(math.atan(2.0 ** -s) / (2 * math.pi) * (1 << Z_W) + 0.5)) for s in SIG_C]
LIN = [1 << (16 - s) for s in SIG_L]
ATANH = [int(math.floor(math.atanh(2.0 ** -s) * (1 << 16) + 0.5)) for s in SIG_H]
K13 = math.prod(math.sqrt(1 + 2.0 ** (-2 * s)) for s in SIG_C)
KH13 = math.prod(math.sqrt(1 - 2.0 ** (-2 * s)) for s in SIG_H)
X0_CR = int(math.floor(MAXO * 64 / K13 + 0.5))
X0_HR = int(math.floor((1 << 17) / KH13 + 0.5))
NS = (13, 12, 11, 10)


def wrap(v, w):
    h = 1 << (w - 1)
    return ((v + h) & ((1 << w) - 1)) - h


def run(mu, vec, sig, al, x, y, z, n):
    wr = 0
    for i in range(n):
        s = sig[i]
        dn = (y >= 0) if vec else (z < 0)          # True: d = -1
        ys, xs = y >> s, x >> s
        if mu == 1:
            xf = np.where(dn, x + ys, x - ys)
        elif mu == -1:
            xf = np.where(dn, x - ys, x + ys)
        else:
            xf = x
        yf = np.where(dn, y - xs, y + xs)
        zf = np.where(dn, z + al[i], z - al[i])
        xn, yn, zn = wrap(xf, XY_W), wrap(yf, XY_W), wrap(zf, Z_W)
        wr += int(np.count_nonzero(xn != xf) + np.count_nonzero(yn != yf) + np.count_nonzero(zn != zf))
        x, y, z = xn, yn, zn
    return x, y, z, wr


def rnd(v, s):
    r = (v + (1 << (s - 1))) >> s
    return np.clip(r, -MAXO, MAXO), int(np.count_nonzero((r > MAXO) | (r < -MAXO)))


def ref(val, frac):
    return np.clip(np.floor(val * (1 << frac) + 0.5), -MAXO, MAXO).astype(np.int64)


def show(name, dom, npts, rows):
    for key, per in rows.items():
        cells = []
        for n in NS:
            e, at = per[n]
            cells.append("n%d %d @%s" % (n, e, at))
        print("%-3s %-14s %-44s pts %9d | %s" % (name, key, dom, npts, " | ".join(cells)))


def worst(err, inputs):
    k = int(np.argmax(err))
    return int(err[k]), tuple(int(a[k]) for a in inputs)


def main():
    out = {}
    # CR: all 4096 codes, v4 fold
    c = np.arange(4096, dtype=np.int64)
    q = c >> 10
    zq = np.select([q == 0, q == 1, q == 2], [c, 2048 - c, c - 2048], 4096 - c)
    rows = {"sin": {}}
    for n in NS:
        x, y, z, wr = run(1, False, SIG_C, ATAN_T, np.full_like(c, X0_CR), np.zeros_like(c), zq << 6, n)
        o, sat = rnd(y, 6)
        o = np.where(q >= 2, -o, o)
        r = ref(MAXO / 2048 * np.sin(2 * np.pi * c / 4096), 11)
        rows["sin"][n] = worst(np.abs(o - r), (c,)) + ()
        out[("CR", n)] = (wr, sat)
    show("CR", "all 4096 codes", 4096, rows)

    # CV: x in [0, 2047], y in [-2048, 2047], x^2 + y^2 <= 2048^2; angle domain also r >= 64/2048
    xs_, ys_ = np.meshgrid(np.arange(0, 2048, dtype=np.int64), np.arange(-2048, 2048, dtype=np.int64), indexing="ij")
    m = xs_ * xs_ + ys_ * ys_ <= 2048 * 2048
    xi, yi = xs_[m], ys_[m]
    ma = xi * xi + yi * yi >= 64 * 64
    rows = {"mag Q2.10": {}, "ang turn/4096": {}}
    for n in NS:
        x, y, z, wr = run(1, True, SIG_C, ATAN_T, xi << 6, yi << 6, np.zeros_like(xi), n)
        om, s1 = rnd(x, 7)
        oa, s2 = rnd(z, 6)
        rows["mag Q2.10"][n] = worst(np.abs(om - ref(K13 * np.hypot(xi, yi) / 2048, 10)), (xi, yi))
        ea = np.abs(oa - ref(np.arctan2(yi, xi) / (2 * np.pi), 12))
        rows["ang turn/4096"][n] = worst(np.where(ma, ea, 0), (xi, yi))
        out[("CV", n)] = (wr, s1 + s2)
    show("CV", "x>=0, r<=1 (angle: r>=1/32)", int(m.sum()), rows)

    # LR: all x, z codes; y0 in a set covering both parities and the extremes (y0 adds a multiple of 64)
    xs_, zs_ = np.meshgrid(np.arange(-2048, 2048, dtype=np.int64), np.arange(-2048, 2048, dtype=np.int64), indexing="ij")
    xi, zi = xs_.ravel(), zs_.ravel()
    rows = {"y Q2.10": {n: (-1, None) for n in NS}}
    for y0 in (-2048, -2047, -1, 0, 1, 2046, 2047):
        yi = np.full_like(xi, y0)
        for n in NS:
            x, y, z, wr = run(0, False, SIG_L, LIN, xi << 6, yi << 6, zi << 5, n)
            oy, s1 = rnd(y, 7)
            e = worst(np.abs(oy - ref(yi / 2048 + xi * zi / 2048 / 2048, 10)), (xi, yi, zi))
            if e[0] > rows["y Q2.10"][n][0]:
                rows["y Q2.10"][n] = e
            w0, s0 = out.get(("LR", n), (0, 0))
            out[("LR", n)] = (w0 + wr, s0 + s1)
    show("LR", "all x,z x y0 in 7 values", xi.size * 7, rows)

    # LV: x in [64, 2047], |y| <= x
    xs_, ys_ = np.meshgrid(np.arange(64, 2048, dtype=np.int64), np.arange(-2048, 2048, dtype=np.int64), indexing="ij")
    m = np.abs(ys_) <= xs_
    xi, yi = xs_[m], ys_[m]
    rows = {"y/x Q2.10": {}}
    for n in NS:
        x, y, z, wr = run(0, True, SIG_L, LIN, xi << 6, yi << 6, np.zeros_like(xi), n)
        oz, s1 = rnd(z, 6)
        rows["y/x Q2.10"][n] = worst(np.abs(oz - ref(yi / xi, 10)), (xi, yi))
        out[("LV", n)] = (wr, s1)
    show("LV", "x in [1/32,1), |y|<=x", int(m.sum()), rows)

    # HR: all 4096 z codes
    zi = np.arange(-2048, 2048, dtype=np.int64)
    rows = {"cosh Q2.10": {}, "sinh Q2.10": {}}
    for n in NS:
        x, y, z, wr = run(-1, False, SIG_H, ATANH, np.full_like(zi, X0_HR), np.zeros_like(zi), zi << 5, n)
        oc, s1 = rnd(x, 7)
        os_, s2 = rnd(y, 7)
        rows["cosh Q2.10"][n] = worst(np.abs(oc - ref(np.cosh(zi / 2048), 10)), (zi,))
        rows["sinh Q2.10"][n] = worst(np.abs(os_ - ref(np.sinh(zi / 2048), 10)), (zi,))
        out[("HR", n)] = (wr, s1 + s2)
    show("HR", "all 4096 z codes", 4096, rows)

    # HV: x in [64, 2047], 5|y| <= 4x
    xs_, ys_ = np.meshgrid(np.arange(64, 2048, dtype=np.int64), np.arange(-2048, 2048, dtype=np.int64), indexing="ij")
    m = 5 * np.abs(ys_) <= 4 * xs_
    xi, yi = xs_[m], ys_[m]
    rows = {"mag Q1.11": {}, "atanh Q2.10": {}}
    for n in NS:
        x, y, z, wr = run(-1, True, SIG_H, ATANH, xi << 6, yi << 6, np.zeros_like(xi), n)
        om, s1 = rnd(x, 6)
        oz, s2 = rnd(z, 6)
        rows["mag Q1.11"][n] = worst(np.abs(om - ref(KH13 * np.sqrt(xi * xi - yi * yi) / 2048, 11)), (xi, yi))
        rows["atanh Q2.10"][n] = worst(np.abs(oz - ref(np.arctanh(yi / xi), 10)), (xi, yi))
        out[("HV", n)] = (wr, s1 + s2)
    show("HV", "x in [1/32,1), |y|<=0.8x", int(m.sum()), rows)

    for k in sorted(out):
        print("wraps/sat %s n%d: wraps %d sat %d" % (k[0], k[1], out[k][0], out[k][1]))
    print("K13 %.9f KH13 %.9f X0_CR %d X0_HR %d numpy %s python %s" % (K13, KH13, X0_CR, X0_HR, np.__version__,
                                                                     sys.version.split()[0]))


if __name__ == "__main__":
    main()

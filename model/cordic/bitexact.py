# -*- coding: utf-8 -*-
"""Bit-exact integer model of the unrolled phase -> sin CORDIC (plan V2 §2.1 / stage 1 item 3).

This is the reference the RTL must equal bit for bit (rtl/dut/cordic_sin_pipe.sv).  It models the
datapath only; the pipeline (one fold register, one register per iteration, one output register,
latency ITER + 2, valid with reset, data without reset) is a property of the RTL and is checked by
the testbench, not here.

Per phase code p (0 <= p < 2^P):

  fold      q = p >> (P-2)                         quadrant 0..3
            zq = p            (q = 0)
                 2^(P-1) - p  (q = 1)
                 p - 2^(P-1)  (q = 2)
                 2^P - p      (q = 3)              zq in [0, 2^(P-2)]
            z0 = zq << Z_GUARD ;  neg = (q >= 2)
            x0 = X0 ;  y0 = 0
  iterate   for i in 0..ITER-1:
              d = (z_i >= 0)                        direction from the sign of z only
              x_{i+1} = wrap_XYW(x_i - (y_i >> i))   if d else wrap_XYW(x_i + (y_i >> i))
              y_{i+1} = wrap_XYW(y_i + (x_i >> i))   if d else wrap_XYW(y_i - (x_i >> i))
              z_{i+1} = wrap_ZW (z_i - ATAN[i])      if d else wrap_ZW (z_i + ATAN[i])
            (>> is the arithmetic shift, floor division by 2^i)
  output    s = ROUND_SHIFT ;  r = (y_ITER + 2^(s-1)) >> s          round half up, XY_FRAC -> OUT_W-1
            r = min(r, 2^(OUT_W-1) - 1) ; r = max(r, -(2^(OUT_W-1) - 1))   saturate (symmetric)
            out = -r if neg else r                    sign applied after rounding -> sin(-t) = -sin(t)

Events counted: x/y wraps, z wraps (any is a health failure), output saturations.
"""
from __future__ import annotations

from typing import Dict, List, Optional

from .spec import Params, constants


def wrap(v: int, width: int) -> int:
    m = 1 << width
    v &= m - 1
    return v - m if v >> (width - 1) else v


def fold(p: Params, code: int):
    P = p.phase_bits
    q = code >> (P - 2)
    if q == 0:
        zq = code
    elif q == 1:
        zq = (1 << (P - 1)) - code
    elif q == 2:
        zq = code - (1 << (P - 1))
    else:
        zq = (1 << P) - code
    return q, zq << p.z_guard, q >= 2


class Model:
    def __init__(self, p: Params):
        p.check()
        self.p = p
        self.x0, self.atan, self.const_src = constants(p)
        self.max_out = (1 << (p.out_width - 1)) - 1

    def run(self, code: int, trace: bool = False) -> Dict:
        p = self.p
        q, z, neg = fold(p, code)
        x, y = self.x0, 0
        ev = {"xy_wrap": 0, "z_wrap": 0, "sat": 0}
        tr: Optional[List] = [] if trace else None
        for i in range(p.iterations):
            d = z >= 0
            ys, xs = y >> i, x >> i
            xf = x - ys if d else x + ys
            yf = y + xs if d else y - xs
            zf = z - self.atan[i] if d else z + self.atan[i]
            xn, yn, zn = wrap(xf, p.xy_width), wrap(yf, p.xy_width), wrap(zf, p.z_width)
            ev["xy_wrap"] += (xn != xf) + (yn != yf)
            ev["z_wrap"] += zn != zf
            if tr is not None:
                tr.append({"i": i, "x": x, "y": y, "z": z, "d": int(d)})
            x, y, z = xn, yn, zn
        s = p.round_shift
        r = (y + (1 << (s - 1))) >> s
        if r > self.max_out or r < -self.max_out:
            ev["sat"] = 1
            r = max(-self.max_out, min(self.max_out, r))
        out = -r if neg else r
        res = {"code": code, "quadrant": q, "out": out, "y_final": y, "x_final": x, "z_final": z, "events": ev}
        if tr is not None:
            res["trace"] = tr
        return res

    def sweep(self) -> List[int]:
        return [self.run(c)["out"] for c in range(1 << self.p.phase_bits)]

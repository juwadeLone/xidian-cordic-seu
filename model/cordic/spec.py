# -*- coding: utf-8 -*-
"""Parameters and integer constants of the phase -> sin CORDIC (plan V2 §2.1, stage 1).

Everything here is integer arithmetic on Python ints, so the model gives the same bits on any
Python >= 3.8 and needs no third-party package (the lab host has none installed, D006).

Number formats (all two's complement):
  phase  p      unsigned, PHASE_BITS (12) bits; theta = 2*pi*p / 2^PHASE_BITS.
  z             signed, Z_W = PHASE_BITS + Z_GUARD bits; one turn = 2^Z_W units
                (so z covers [-1/2, 1/2) turn; |z| never exceeds a quarter turn here).
  x, y          signed, XY_W bits, XY_FRAC = XY_W - XY_HEAD fraction bits.
  out           signed, OUT_W bits, Q1.(OUT_W-1), range [-(2^(OUT_W-1)-1), 2^(OUT_W-1)-1].

Constants (round to nearest, ties away from zero via int(v + 0.5) on positive values):
  ATAN[i] = round(atan(2^-i) / (2*pi) * 2^Z_W),  i = 0..ITER-1
  X0      = round(K_ITER * A * 2^ROUND_SHIFT),  K_ITER = prod_i 1/sqrt(1 + 2^-2i),
            A = 2^(OUT_W-1) (amp_minus1 False: = K * 2^XY_FRAC) or 2^(OUT_W-1)-1 (amp_minus1 True)
They are computed with mpmath at 60 digits when mpmath is present, else with math (double);
`constants()` records which, and the two agree for every parameter set the pilot scans
(checked in tests/test_model.py).
"""
from __future__ import annotations

import json
import math
from dataclasses import asdict, dataclass, field
from typing import Tuple

PHASE_BITS = 12


@dataclass(frozen=True)
class Params:
    iterations: int          # ITER: number of rotation stages
    xy_width: int            # XY_W
    z_guard: int             # Z_GUARD: z fraction bits below the phase LSB
    out_width: int           # OUT_W
    xy_head: int = 2         # XY_HEAD: integer bits incl. sign (|x|,|y| < 2^(XY_HEAD-1))
    phase_bits: int = PHASE_BITS
    amp_minus1: bool = False  # amplitude A = 2^(OUT_W-1)-1 instead of 2^(OUT_W-1) (fewer output saturations)

    @property
    def xy_frac(self) -> int:
        return self.xy_width - self.xy_head

    @property
    def z_width(self) -> int:
        return self.phase_bits + self.z_guard

    @property
    def round_shift(self) -> int:
        """Fraction bits dropped at the output: XY_FRAC -> OUT_W - 1."""
        return self.xy_frac - (self.out_width - 1)

    @property
    def amplitude(self) -> int:
        """Target amplitude A in output LSB: f0 approximates A*sin(theta)."""
        return (1 << (self.out_width - 1)) - (1 if self.amp_minus1 else 0)

    @property
    def x0_scale_num(self) -> int:
        """X0 = round(K * x0_scale_num): 2^XY_FRAC scaled by A / 2^(OUT_W-1)."""
        return self.amplitude << self.round_shift

    def check(self) -> None:
        if self.phase_bits < 3:
            raise ValueError("phase_bits < 3")
        if self.iterations < 1 or self.iterations > self.z_width:
            raise ValueError("iterations outside 1..z_width")
        if self.round_shift < 1:
            raise ValueError("xy_frac must exceed out_width - 1 (round_shift >= 1)")
        if self.xy_head < 2:
            raise ValueError("xy_head < 2 cannot hold |y| up to 1")

    def tag(self) -> str:
        return "p%d_n%d_w%d_g%d_o%d_h%d%s" % (self.phase_bits, self.iterations, self.xy_width,
                                             self.z_guard, self.out_width, self.xy_head,
                                             "_am1" if self.amp_minus1 else "")

    def to_json(self) -> dict:
        d = asdict(self)
        d.update(xy_frac=self.xy_frac, z_width=self.z_width, round_shift=self.round_shift, amplitude=self.amplitude)
        return d



def _mp():
    import mpmath  # noqa: WPS433
    return mpmath


def constants(p: Params) -> Tuple[int, Tuple[int, ...], str]:
    """(X0, ATAN tuple, source) for parameter set p."""
    try:
        mp = _mp()
        mp.mp.dps = 60
        k = mp.mpf(1)
        for i in range(p.iterations):
            k /= mp.sqrt(1 + mp.mpf(2) ** (-2 * i))
        x0 = int(mp.floor(k * p.x0_scale_num + mp.mpf("0.5")))
        atan = tuple(int(mp.floor(mp.atan(mp.mpf(2) ** -i) / (2 * mp.pi) * mp.mpf(2) ** p.z_width + mp.mpf("0.5")))
                     for i in range(p.iterations))
        return x0, atan, "mpmath %s dps 60" % mp.__version__
    except ImportError:
        return constants_double(p) + ("math (double)",)


def constants_double(p: Params) -> Tuple[int, Tuple[int, ...]]:
    k = 1.0
    for i in range(p.iterations):
        k /= math.sqrt(1.0 + 2.0 ** (-2 * i))
    x0 = int(math.floor(k * p.x0_scale_num + 0.5))
    atan = tuple(int(math.floor(math.atan(2.0 ** -i) / (2 * math.pi) * 2.0 ** p.z_width + 0.5))
                 for i in range(p.iterations))
    return x0, atan


def dump(p: Params) -> str:
    x0, atan, src = constants(p)
    return json.dumps({"params": p.to_json(), "x0": x0, "atan": list(atan), "constants_source": src}, indent=1)

# -*- coding: utf-8 -*-
"""Essential-bit census of the TMR build (cordic_sin_tmr_c1 behind cseu_tmr_top).

Thin wrapper over mapping/census.py: the design-specific pieces are the iteration
labels and nothing else.  census.py on this branch also accepts a multi-region dump
(`regions` meta = several clock regions; single-region runs are unchanged), which the
TMR DUT needs because its four pblocks span X0Y0/X0Y1/X0Y5/X0Y6
(docs/tmr_baseline/TMR工程方案_v0.md §2.2).

The TMR DUT hierarchy is

    u_dut/u_tmr/gen_dom[<d>].gen_st[<j>].u_iter/   cordic_sin_iter of domain d=0..2, stage j=0..12
    u_dut/u_tmr/gen_dom[<d>].<rest>                per-domain fold registers (fz/fneg/fv, boundary 0)
    u_dut/u_tmr/gen_vot0.u_vot/                    majority voter of boundary 0
    u_dut/u_tmr/gen_vot[<j>].u_vot/                majority voter of boundary j = 1..13
    u_dut/u_tmr/<rest>                             shared surface: zq fold, voted-bus distribution,
                                                 output rounding/saturation, sin_q/valid_q

so the iteration label of an object is "<domain><stage>" with domain a/b/c for
gen_dom[0/1/2] (e.g. "a5" = domain A stage 5), "<domain>F" for the per-domain fold
registers, "v<j>" for voter j, and "top" for the shared u_dut surface -- exactly the
labels census.py's iters_of reports for non-matching DUT objects.  Everything else --
bit classes, LUT reachability, self-checks G1/G2, the TSV/JSON schema -- is identical.

    python mapping/census_tmr.py --ebd <build>/cseu_tmr_top.ebd --ebc <build>/cseu_tmr_top.ebc \
        --dump <dump dir> --out <dir> [--expect-ebd-sha256 H] [--expect-ebc-sha256 H] \
        [--expect-columns "..."]
(or --frames instead of --ebd/--ebc, as census.py).
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import census  # noqa: E402

# kept for documentation; iters_of below replaces census.iters_of entirely
census.ITER_RE = re.compile(r"u_dut/u_tmr/gen_dom\[(\d)\]\.gen_st\[(\d+)\]\.u_iter/")

STAGE_RE = re.compile(r"gen_dom\[(\d)\]\.gen_st\[(\d+)\]")
FOLD_RE = re.compile(r"gen_dom\[(\d)\]")
VOT_RE = re.compile(r"gen_vot0|gen_vot\[(\d+)\]")
_DOML = "abc"


def iters_of(names):
    out = set()
    for n in names:
        if not n.startswith("u_dut/"):
            continue
        m = STAGE_RE.search(n)
        if m:
            out.add("%s%s" % (_DOML[int(m.group(1))], m.group(2)))
            continue
        m = FOLD_RE.search(n)
        if m:
            out.add("%sF" % _DOML[int(m.group(1))])
            continue
        m = VOT_RE.search(n)
        if m:
            g = m.group(1)
            out.add("v%s" % (g if g is not None else "0"))
            continue
        out.add("top")
    return out


census.iters_of = iters_of

if __name__ == "__main__":
    sys.exit(census.main())

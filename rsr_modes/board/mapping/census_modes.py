#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Essential-bit census wrapper for the multi-mode board builds
(cordic_unprot_modes / cordic_rsr_modes behind cseu_*_modes_top).

Thin wrapper over V32 mapping/census.py (unchanged): the only design-specific piece
is the iteration regex, identical to rsr_v4p board_v4 census_v4p_v4.py.  Both DUTs
use the same stage hierarchy

    u_dut/g_st[<j>].u_st/     one rsr_modes_stage per pipeline stage j = 0..12
    u_dut/<rest>              module top level (fold/pre, output stage, ctrl ...)

so the iteration label of an object is its stage index j ("top" for everything else
under u_dut/, exactly as census.py's iters_of already reports non-iterating DUT
objects).  Everything else -- bit classes, LUT reachability, self-checks G1/G2, the
TSV/JSON schema -- is identical.

    python3 mapping/census_modes.py --ebd <build>/<top>.ebd --ebc <build>/<top>.ebc \
        --dump <dump dir> --out <dir> [--expect-ebd-sha256 H] [--expect-ebc-sha256 H] \
        [--expect-columns "..."]
(or --frames instead of --ebd/--ebc, as census.py).
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

# Local copies first (census.py / census_tmr.py live in this directory); the repo
# mapping dir supplies bitmap.py, whose REPO-relative prjxray-db / frame_table
# lookups resolve inside this worktree (no machine-specific paths).
_HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(_HERE.parents[2] / "mapping"))
sys.path.insert(0, str(_HERE))
import census  # noqa: E402

# rsr_modes_stage generate scope: g_st[j].u_st -- the iteration label is the stage index j.
census.ITER_RE = re.compile(r"^u_dut/g_st\[(\d+)\]\.u_st/")

if __name__ == "__main__":
    sys.exit(census.main())

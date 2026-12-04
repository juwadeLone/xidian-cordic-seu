#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Same-methodology essential-bit census wrapper for RSR-v4P v4 (u_dut/g_st[j].u_st/)."""
from __future__ import annotations

import re
import sys

sys.path.insert(0, "/home/xdu/l/cordic_seu_work/20261123-lab-rsr-v32g4/src/mapping")
import census  # noqa: E402

census.ITER_RE = re.compile(r"^u_dut/g_st\[(\d+)\]\.u_st/")

if __name__ == "__main__":
    sys.exit(census.main())

# -*- coding: utf-8 -*-
"""Run one host/inject_tmr.py invocation unchanged against the Sc-D simulated board."""
import sys, types
from pathlib import Path
HERE = Path(__file__).resolve().parent
HOST = HERE.parent
sys.path.insert(0, str(HOST))
sys.path.insert(0, str(HERE))
import inject_tmr  # noqa: E402
from cseu import udp as UDP  # noqa: E402
from sim_board import Clock  # noqa: E402
from sim_scd_inject import SimScdBoard, fake_iface_addrs, fake_udp_read_out, read_targets, behaviour_for  # noqa: E402

inject_tmr.Board = SimScdBoard
inject_tmr.time = types.SimpleNamespace(monotonic=Clock.monotonic, sleep=Clock.sleep)
UDP.iface_addrs = fake_iface_addrs
UDP.udp_read_out = fake_udp_read_out

if __name__ == "__main__":
    argv = sys.argv[1:]
    if "--targets" in argv:
        tp = Path(argv[argv.index("--targets") + 1])
        hdr, *lines = tp.read_text().splitlines()
        cols = hdr.split("\t")
        for ln in lines:
            if ln.strip():
                r = dict(zip(cols, ln.split("\t")))
                r.setdefault("plane", "tmr_a"); r.setdefault("map_bnd", "-")
                # The runner's three-column group is subclass|stage|map_bnd; use a benign
                # synthetic T flag only when a map boundary is present.
                g = (r.get("group") or "").split("|")
                r["map_bnd"] = g[2] if len(g) > 2 else "-"
                SimScdBoard.behaviors[r["sem_n"].upper()] = behaviour_for(r)
    sys.exit(inject_tmr.main(argv))

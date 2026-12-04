# -*- coding: utf-8 -*-
"""Run host/health_check.py unchanged against the Sc-D simulated board.
All command-line arguments are the real health_check arguments; a missing or
wrong --iterations 12 therefore fails exactly as it would on hardware."""
import sys
from pathlib import Path
HERE = Path(__file__).resolve().parent
HOST = HERE.parent
sys.path.insert(0, str(HOST))
sys.path.insert(0, str(HERE))
import health_check  # noqa: E402
from cseu import udp as UDP  # noqa: E402
from sim_scd_inject import SimScdBoard, fake_iface_addrs, fake_udp_read_out  # noqa: E402

health_check.Board = SimScdBoard
UDP.iface_addrs = fake_iface_addrs
UDP.udp_read_out = fake_udp_read_out

if __name__ == "__main__":
    sys.exit(health_check.main(sys.argv[1:]))

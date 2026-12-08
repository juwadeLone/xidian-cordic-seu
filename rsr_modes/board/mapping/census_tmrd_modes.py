# -*- coding: utf-8 -*-
"""Essential-bit census of the TMR-HV-D board build (cordic_tmr_modes_diag behind
cseu_tmrd_modes_top).

Adapted from origin/tmr12-v0:mapping/census_tc2d.py for the modes_board hierarchy:
the only semantic change is OBS_PREFIX "u_dut/u_tmr/u_obs/" -> "u_dut/u_obs/" (the
diag wrapper instantiates cordic_tmr_modes_diag directly as u_dut, so the observer
sits at u_dut/u_obs/).  census.py / census_tmr.py are the verbatim tmr12-v0 copies
in this directory (multi-region dump support); bitmap.py resolves from the V32
mapping dir on sys.path (identical file, REPO-relative prjxray-db lookup).

Two TMR-D additions (task card §2.2 of 20261121-tmr-d3, carried over):

  iteration label "diag"   objects under u_dut/u_obs/ label "diag" before the
                           other rules, so the observer is a plane of its own.

  --obs-pips <table>       OBSPIP rows of mapping/tmrd_pip_loads_modes.tcl:
                           "OBSPIP <net> <tile> <src> <dst> only|driven".  For each row
                           the net that the (tile, dst) wire is attributed to is replaced
                           by the pseudo net "u_dut/u_obs/~tap/<net>" whose loads are
                           a single observer driver object, so the bit's iteration set is
                           {diag} and its object list names the observer side.  On the
                           remaining (trunk) pips of the same nets the observer loads are
                           removed from the net's load list.

    python3 mapping/census_tmrd_modes.py --ebd <cseu_tmrd_modes_top.ebd> \
        --ebc <cseu_tmrd_modes_top.ebc> --dump <dump dir> \
        --obs-pips <tmrd_pip_loads.tsv> --out <dir> \
        [--expect-ebd-sha256 H] [--expect-ebc-sha256 H] [--expect-columns "..."]
(or --frames instead of --ebd/--ebc, as census.py; --obs-pips may be "-" or an empty
file for the regression run)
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
import census  # noqa: E402  (tmr12-v0 multi-region copy in this directory)
import census_tmr  # noqa: E402  (registers nothing at import; its iters_of is reused below)

OBS_PREFIX = "u_dut/u_obs/"
OBS_PSEUDO = OBS_PREFIX + "~tap/"
_OBS_ROWS = []


def iters_of(names):
    """TMR-D iteration labels.  Domain-owned voter objects are labelled with their
    domain and voter boundary; stage outputs/inputs use domain letters as before."""
    out = set()
    for n in names:
        if not n.startswith("u_dut/"):
            continue
        if n.startswith(OBS_PREFIX):
            out.add("diag")
            continue
        m = re.search(r"gen_dom\[(\d)\]\.gen_st\[(\d+)\]", n)
        if m:
            out.add("%s%s" % ("abc"[int(m.group(1))], m.group(2)))
            continue
        m = re.search(r"gen_dom\[(\d)\]\.gen_vot\[(\d+)\]", n)
        if m:
            out.add("%sv%s" % ("abc"[int(m.group(1))], m.group(2)))
            continue
        m = re.search(r"gen_dom\[(\d)\]\.u_vot0", n)
        if m:
            out.add("%sv0" % "abc"[int(m.group(1))])
            continue
        m = re.search(r"gen_dom\[(\d)\]\.u_round", n)
        if m:
            out.add("%sr12" % "abc"[int(m.group(1))])
            continue
        m = re.search(r"gen_dom\[(\d)\]", n)
        if m:
            out.add("%sF" % "abc"[int(m.group(1))])
            continue
        if "u_vot_out" in n:
            out.add("vout")
            continue
        out.add("top")
    return out


def _load_obs_pips(path):
    """-> [(net, tile, dst, flag)]; "-" or a missing/empty file means the empty table."""
    rows = []
    if not path or str(path) == "-":
        return rows
    for line in open(path, encoding="utf-8"):
        p = line.split()
        if not p or p[0] == "#":
            continue
        if p[0] == "OBSNET":
            continue
        if p[0] != "OBSPIP" or len(p) < 6:
            raise SystemExit("%s: bad row %r" % (path, line.strip()[:80]))
        if p[5] not in ("only", "driven"):
            raise SystemExit("%s: bad flag in %r" % (path, line.strip()[:80]))
        rows.append((p[1], p[2], p[4], p[5]))
    return rows


class TmrdDump(census.Dump):
    """census.Dump plus the --obs-pips rewiring (task card §2.2).  With an empty table this
    object is byte-for-byte equivalent to census.Dump."""

    def __init__(self, d):
        super().__init__(d)
        if not _OBS_ROWS:
            return
        rewired = 0
        for net, tile, dst, _flag in _OBS_ROWS:
            pseudo = OBS_PSEUDO + net
            occ = self.dst_occ.get((tile, dst))
            if occ is None or net not in occ:
                continue                    # wire not in the dump: nothing to rewire
            occ.discard(net)
            occ.add(pseudo)
            if pseudo not in self.nets:
                self.nets[pseudo] = ("?", [OBS_PREFIX + "~drv"], [])
            rewired += 1
        # strip the observer loads of the touched nets: on the remaining trunk pips the
        # observer must not contribute to the label (mixed-net rule of the card)
        for net, _tile, _dst, _flag in _OBS_ROWS:
            if net not in self.nets:
                continue
            ty, drv, lds = self.nets[net]
            lds = [c for c in lds if not c.startswith(OBS_PREFIX)]
            self.nets[net] = (ty, drv, lds)
        census.say("obs_pips_rows", len(_OBS_ROWS), "rewired_wires", rewired)


def main(argv=None):
    global _OBS_ROWS
    argv = list(sys.argv[1:] if argv is None else argv)
    obs = None
    rest = []
    i = 0
    while i < len(argv):
        if argv[i] == "--obs-pips":
            obs = argv[i + 1]
            i += 2
        else:
            rest.append(argv[i])
            i += 1
    _OBS_ROWS = _load_obs_pips(obs)
    census.Dump = TmrdDump
    census.iters_of = iters_of
    return census.main(rest)


if __name__ == "__main__":
    sys.exit(main())

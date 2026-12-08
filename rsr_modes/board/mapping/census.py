"""DUT essential-bit census of the injection build (plan V2 section 3.5 and stage 2 item 3; D019).

Every essential bit (.ebd) in the DUT frame columns is mapped with the frame table of D005 and the
Project X-Ray kintex7 bit tables (mapping/bitmap.py) and put in one class of plan V2 section 3.5:

  lut_init    LUT INIT bit of a LUT in logic (ROM) mode
  routing     INT-tile switch (PIP) bit
  clb_ff_mux  FF / latch settings, slice muxes, SLICEM mode bits (static configuration)
  carry4      CARRY4.*CY0 and PRECYINIT bits
  dynamic     INIT bit of a LUT in RAM / SRL mode (decided from the .ebc mode bits; must be 0, V2 2.1)
  unknown     no bit-table feature (reason "no_feature") or in word 50 (reason "word50")

No class is left out of the denominator; an unknown bit is counted like any other.  Each bit is
attributed to the objects of the routed checkpoint (mapping/census_dump.tcl): the LUT cells on the
BEL, the cells of the slice (FF / mux / CARRY4), or the nets that use the switch's destination wire.
Nothing here simulates a fault: it reads the healthy bitstream and the routed netlist only (no fault
simulation in the sense of AGENTS.md).

Schema cordic_census/v2 (D026).  LUT INIT bits are labelled from the slice configuration (class
SliceModel): the consumers of O6 / O5 (cells, CARRY4 S / DI, FF / 5FF / output muxes, routed pins,
decoded from the .ebc), the state of the six LUT pins (signal, tied 0 / 1, undriven) and whether a
CARRY4 consumer reaches a used carry output.  Columns lut_bit (letter + INIT index), lut_kind (cell6 / cell5 / pair /
route_thru / const / no_consumer), reads (O6 / O5 / O6+O5 / unread_low_half / unread_high_half /
unread_no_consumer), reach (report only; assumes an undriven pin reads 1), lut_pins, lut_consumers.
v1 (D019) labelled from the cells alone and called the router's route-throughs and constant LUTs
"unread_no_cell" (D021 item 1).

Self-checks, ported from the WP6-A checker (reference/ftd_wp6/scripts/k7_mod/wp6a_attrib.py,
check_g1 / check_g2; author rulings of 2026-10-16 kept):
  G1   every pip of the dump in an INT tile of a DUT column: its bit-table bits read from the .ebc
       (positive = 1, inverted = 0).  Gate >= 0.995 (as WP6-A; WP6-A measured 1.0).
  G2   LUT INIT, LUTs on a 6LUT whose 5LUT is empty, in DUT columns: physical truth table from the
       logical INIT and the pin map against the .ebc; A6-pinned LUTs judge all 64 bits, the others
       INIT[32..63] only, and must have A6 VCC-tied or undriven.  Gate: 100 %.
  G2p  new, report only: 6LUT + 5LUT pairs and lone 5LUTs (LUT6_2 use, not covered by WP6-A G2,
       stage-0 report 2.4 item 2): INIT[32..63] from the 6LUT cell, INIT[0..31] from the 5LUT cell.
  G3   new (D026), report only: every read LUT output's configured function is independent of the
       pins with no routing into them (checks the site-pin reading of the slice model).
  G1 is reported for pip rows (as WP6-A) and for distinct pips (D021 item 2); both must pass.
JSON outputs are written with LF line ends on every platform; census_bits.tsv.gz is gzip with
mtime 0, but its bytes depend on the zlib version, so compare re-runs on the decompressed content.

  python mapping/census.py --ebd <cseu_top.ebd> --ebc <cseu_top.ebc> --dump <dump dir> --out <dir>
         [--expect-ebd-sha256 H] [--expect-ebc-sha256 H] [--expect-columns "1:16 1:18 ..."]
  python mapping/census.py --frames <out>/frames_region.tsv.gz --dump <dump dir> --out <dir> ...
         (offline re-run from the region extract; no device-wide column table)

Outputs in --out: census_summary.json, census_bits.tsv.gz, selfcheck.json, and with full files
device_columns.tsv and frames_region.tsv.gz (all frames of the region's columns, both files).
Console lines "CENSUS <key> <value>"; the last is "CENSUS done ok" or "CENSUS done FAIL <reasons>";
exit code 0 / 1.  Python 3.10 (lab host), standard library only.
"""
import argparse
import gzip
import json
import re
import sys
import time
from collections import Counter, defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import bitmap as bm  # noqa: E402

G1_GATE = 0.995
PIP_TILE_RE = re.compile(r"^(CLBLL|CLBLM|INT|DSP|BRAM)_([LR])_X(\d+)Y(\d+)$")
PIP_RE = re.compile(r"^([^/]+)/([A-Z0-9_]+)\.(.+?)(->>|->)(.+)$")
ITER_RE = re.compile(r"^u_dut/u_cordic/gen_iter\[(\d+)\]\.u_iter/")
LUT_BEL_PIN_RE = re.compile(r"/[A-D][56]LUT/A(\d)$")
MODE_RE = re.compile(r"LUT\.(RAM|SRL|SMALL)\b|WA[78]USED")
WPW = bm.WPW


def say(*a):
    print("CENSUS " + " ".join(str(x) for x in a), flush=True)


# ------------------------------------------------------------- bitstream text files

def read_bitfile(path, want_las, popcount=False):
    """Stream a .ebd / .ebc (Xilinx ASCII bitstream: text header, then one 32-character binary word
    per line, 101 words per frame, frame 0 = pad, LA = frame index - 1).
    -> dict(header=[...], n_words, n_frames, frames={la: [101 ints]}, pop=[(pop excl. word 50,
       pop of word 50)] per frame index if popcount)."""
    header, frames, pop = [], {}, []
    cur, n, p0, p50 = [], 0, 0, 0
    with open(path, "r", encoding="ascii", errors="replace") as f:
        for line in f:
            s = line.strip()
            if len(s) == 32 and not s.strip("01"):
                w = int(s, 2)
                wd = n % WPW
                cur.append(w)
                if popcount and w:
                    c = w.bit_count()
                    if wd == bm.ECC_WORD:
                        p50 += c
                    else:
                        p0 += c
                n += 1
                if wd == WPW - 1:
                    la = n // WPW - 2
                    if la in want_las:
                        frames[la] = cur
                    cur = []
                    if popcount:
                        pop.append((p0, p50))
                        p0 = p50 = 0
            elif n == 0:
                header.append(line.rstrip("\r\n"))
            elif s:
                raise SystemExit("%s: unexpected line after the header: %r" % (path, s[:60]))
    if n % WPW:
        raise SystemExit("%s: %d words, not a multiple of %d" % (path, n, WPW))
    return {"header": header, "n_words": n, "n_frames": n // WPW, "frames": frames, "pop": pop}


def header_bits(header):
    for h in header:
        m = re.match(r"^Bits:\s*(\d+)", h)
        if m:
            return int(m.group(1))
    return None


def write_frames(path, las, ebd_frames, ebc_frames, meta):
    with gzip.open(path, "wt", encoding="ascii", newline="\n") as f:
        for k in sorted(meta):
            f.write("# %s\t%s\n" % (k, meta[k]))
        for la in sorted(las):
            f.write("%d\t%s\t%s\n" % (la, " ".join("%08x" % w for w in ebd_frames[la]),
                                      " ".join("%08x" % w for w in ebc_frames[la])))


def read_frames(path):
    meta, ebd, ebc = {}, {}, {}
    with gzip.open(path, "rt", encoding="ascii") as f:
        for line in f:
            if line.startswith("#"):
                k, _, v = line[2:].rstrip("\n").partition("\t")
                meta[k] = v
                continue
            la, a, b = line.rstrip("\n").split("\t")
            ebd[int(la)] = [int(x, 16) for x in a.split()]
            ebc[int(la)] = [int(x, 16) for x in b.split()]
    return meta, ebd, ebc


# ------------------------------------------------------------- bit tables (WP6-A checker)

def load_feature_db():
    """{tile_type: {feature: [(frame, bit, positive)]}}, {tile_type: set((frame, bit))}"""
    feat, mask = {}, {}
    for tt in bm.TILE_TYPES:
        idx = defaultdict(list)
        for line in (bm.DB_DIR / f"segbits_{tt}.db").open():
            f = line.split()
            for tok in f[1:]:
                a, b = tok.lstrip("!").split("_")
                idx[f[0]].append((int(a), int(b), not tok.startswith("!")))
        feat[tt] = dict(idx)
        mask[tt] = set()
        mp = bm.DB_DIR / f"mask_{tt}.db"
        if mp.is_file():
            for line in mp.open():
                f = line.split()
                if len(f) >= 2 and f[0] == "bit":
                    a, b = f[1].split("_")
                    mask[tt].add((int(a), int(b)))
    return feat, mask


def load_ppips():
    out = {}
    for tt in bm.TILE_TYPES:
        idx = {}
        pp = bm.DB_DIR / f"ppips_{tt}.db"
        if pp.is_file():
            for line in pp.open():
                f = line.split()
                if len(f) >= 2:
                    idx[f[0]] = f[1]
        out[tt] = idx
    return out


def word_off(row):
    return 2 * row + (1 if row >= 25 else 0)


class ColumnIndex:
    """tile -> (la, wd, lsb) resolver following map_bit (WP6-A wp6a_attrib.ColumnIndex)."""

    def __init__(self, cols):
        self.by_key = defaultdict(list)
        for c in cols:
            kind = c["tile_kind"]
            if not kind.startswith(("CLBLL", "CLBLM", "DSP", "BRAM")):
                continue
            if c["n_minors"] not in (28, 36) or c.get("frame_lo") is None:
                continue
            side = "L" if kind.endswith("_L") else "R"
            ry = int(c["clock_region"][-1])
            self.by_key[(ry, int(c["tile_x"]), side)].append(c)

    def resolve(self, tile, frame, bit):
        m = PIP_TILE_RE.match(tile)
        if not m:
            return None
        kind, side, x, y = m.group(1), m.group(2), int(m.group(3)), int(m.group(4))
        ry, row = y // 50, y % 50
        for c in self.by_key.get((ry, x, side)) or []:
            if frame >= c["n_minors"]:
                continue
            if c["tile_kind"].startswith(("DSP", "BRAM")) and kind.startswith(("DSP", "BRAM")):
                r0 = row - row % 5
                return (c["frame_lo"] + frame, word_off(r0) + bit // 32, bit % 32)
            if c["tile_kind"].startswith(("CLBLL", "CLBLM")) and kind.startswith(("INT", "CLBLL", "CLBLM")):
                return (c["frame_lo"] + frame, word_off(row) + bit // 32, bit % 32)
            if c["tile_kind"].startswith(("DSP", "BRAM")) and kind.startswith("INT"):
                return (c["frame_lo"] + frame, word_off(row) + bit // 32, bit % 32)
        return None


class Bits:
    """bit(la, wd, lsb) over a {la: [101 words]} map (no pad-frame offset: keys are LAs)."""

    def __init__(self, frames, name):
        self.frames, self.name = frames, name

    def bit(self, la, wd, lsb):
        fr = self.frames.get(la)
        if fr is None or not (0 <= wd < WPW and 0 <= lsb < 32):
            raise IndexError("%s: no frame for la=%s wd=%s lsb=%s" % (self.name, la, wd, lsb))
        return (fr[wd] >> lsb) & 1


# ------------------------------------------------------------- dump

def rc_key_of_tile(tile):
    m = re.match(r"^(CLBL[LM]_[LR]|INT_[LR])_X(\d+)Y(\d+)$", tile)
    return "%d:%d" % (int(m.group(3)) // 50, int(m.group(2))) if m else ""


def tcl_list(s):
    """Split a Tcl list: words separated by white space; a word that starts with '{' runs to its
    matching '}' (nesting counted) and loses that outer pair; a backslash escapes the next character.
    (WP6-A's _braces kept only the braced words of a mixed list such as '{a {b[0]}}' -> drops 'a'.)"""
    out, i, n = [], 0, len(s)
    while i < n:
        while i < n and s[i].isspace():
            i += 1
        if i >= n:
            break
        if s[i] == "{":
            depth, j = 1, i + 1
            while j < n and depth:
                if s[j] == "\\":
                    j += 2
                    continue
                depth += {"{": 1, "}": -1}.get(s[j], 0)
                j += 1
            if depth:
                raise ValueError("unbalanced Tcl list: %r" % s[:80])
            out.append(s[i + 1:j - 1])
            i = j
        else:
            w = []
            while i < n and not s[i].isspace():
                if s[i] == "\\" and i + 1 < n:
                    i += 1
                w.append(s[i])
                i += 1
            out.append("".join(w))
    return out


def _braces(s):
    """NET row field '{<Tcl list>}' (bit_attribution_dump writes "{$drv}") -> list of names."""
    s = s.strip()
    if not s:
        return []
    f = tcl_list(s)
    return tcl_list(f[0]) if len(f) == 1 else f


def open_dump(d, name):
    """A dump file, plain or gzipped (the lab pushes census_dump.<x>.tsv.gz)."""
    p = Path(d) / name
    if p.is_file():
        return open(p, encoding="utf-8")
    if Path(str(p) + ".gz").is_file():
        return gzip.open(str(p) + ".gz", "rt", encoding="utf-8")
    raise SystemExit("dump file missing: %s(.gz)" % p)


class Dump:
    def __init__(self, d):
        d = Path(d)
        self.meta = {}
        for line in open_dump(d, "census_dump.meta.tsv"):
            k, _, v = line.rstrip("\n").partition("\t")
            self.meta[k] = v
        self.site_of = {}            # (tile, X index) -> site
        self.site_idx = {}           # (tile, site) -> X index (ascending site X, as WP6-A)
        for line in open_dump(d, "census_dump.sites.tsv"):
            p = line.rstrip("\n").split("\t")
            if len(p) < 3 or p[0] != "SITES":
                continue
            sites = sorted(p[2:], key=lambda s: int(re.search(r"X(\d+)Y", s).group(1)))
            for i, s in enumerate(sites):
                self.site_idx[(p[1], s)] = i
                self.site_of[(p[1], i)] = s
        self.cells = {}              # cell -> (ref, site, site_type, bel_pos, tile)
        self.on_bel = {}             # (site, bel_pos) -> cell
        self.by_site = defaultdict(list)
        for line in open_dump(d, "census_dump.cells.tsv"):
            p = line.rstrip("\n").split("\t")
            if len(p) < 6 or p[0] != "CELL":
                continue
            _t, cell, ref, site, bel, tile = p[:6]
            b = bel.split(".")
            st, pos = (b[0], b[1]) if len(b) == 2 else ("", bel)
            self.cells[cell] = (ref, site, st, pos, tile)
            self.on_bel[(site, pos)] = cell
            self.by_site[site].append((pos, cell))
        self.luts = {}               # cell -> (init string, pinmap string)
        for line in open_dump(d, "census_dump.luts.tsv"):
            p = line.rstrip("\n").split("\t")
            if len(p) >= 3 and p[0] == "LUT":
                self.luts[p[1]] = (p[2], p[3] if len(p) > 3 else "")
        self.lutpins = parse_lutpins(d, "census_dump.lutpins.tsv")
        self.nets = {}               # net -> (type, drivers, loads)
        self.pips = []               # (net, tile, tile type token, src, arrow, dst)
        self.dst_occ = defaultdict(set)
        self.src_occ = defaultdict(set)
        for line in open_dump(d, "census_dump.pips.tsv"):
            p = line.rstrip("\n").split("\t")
            if p[0] == "NET" and len(p) >= 5:
                self.nets[p[1]] = (p[2], _braces(p[3]), _braces(p[4]))
            elif p[0] == "PIP" and len(p) >= 3:
                m = PIP_RE.match(p[2])
                if not m:
                    continue
                tile, tt, src, arrow, dst = m.groups()
                self.pips.append((p[1], tile, tt, src, arrow, dst))
                self.dst_occ[(tile, dst)].add(p[1])
                self.src_occ[(tile, src)].add(p[1])

    def net_const(self, net):
        """0 / 1 for a ground / power net (by type, or by the <const0> / <const1> name), else None."""
        ty = self.nets.get(net, ("?",))[0]
        if ty == "GROUND" or net.endswith("<const0>"):
            return 0
        if ty == "POWER" or net.endswith("<const1>"):
            return 1
        return None

    def net_category(self, net):
        ty, drv, lds = self.nets.get(net, ("?", [], []))
        cells = drv + lds
        nd = sum(1 for c in cells if c.startswith("u_dut/"))
        if ty in ("POWER", "GROUND"):
            return "const"
        side = "dut" if cells and nd == len(cells) else ("iface" if nd else "foreign")
        return side + ("_clock" if ty == "GLOBAL_CLOCK" else "")


def parse_lutpins(d, name):
    """{cell: {A-index: net or ''}} (WP6-A parse_lutpins)."""
    out = {}
    with open_dump(d, name) as f:
        for line in f:
            p = line.rstrip("\n").split("\t")
            if len(p) < 3 or p[0] != "LUTPIN":
                continue
            pins = {}
            for pair in p[2].split(";"):
                if "=" not in pair:
                    continue
                _lg, rest = pair.split("=", 1)
                bp, net = rest.rsplit("@", 1) if "@" in rest else (rest, "")
                bp = bp.split(",")[0]
                m = re.search(r"/A(\d)$", bp)
                if m:
                    pins[int(m.group(1))] = net
            out[p[1]] = pins
    return out


def lut_phys(init_s, pinmap_s):
    """-> (64-entry physical truth table, has_a6, used physical pins) or None (WP6-A check_g2)."""
    m = re.match(r"(\d+)'h([0-9a-fA-F]+)$", init_s)
    if not m:
        return None
    init = int(m.group(2), 16)
    p_of = {}
    for pair in pinmap_s.split(";"):
        if "=" not in pair:
            continue
        lg, bp = pair.split("=", 1)
        am = LUT_BEL_PIN_RE.search(bp.split(",")[0])
        if not am:
            continue
        p_of[int(lg.lstrip("I"))] = int(am.group(1)) - 1
    js = sorted(p_of)
    has_a6 = any(p_of[j] == 5 for j in js)
    phys = []
    for k in range(64):
        v = 0
        for j in js:
            v |= ((k >> p_of[j]) & 1) << j
        phys.append((init >> v) & 1)
    return phys, has_a6, sorted(p_of[j] + 1 for j in js)


def iters_of(names):
    out = set()
    for n in names:
        m = ITER_RE.match(n)
        if m:
            out.add(m.group(1))
        elif n.startswith("u_dut/"):
            out.add("top")
    return out


def side_of_cells(cells):
    if not cells:
        return "unused"
    nd = sum(1 for c in cells if c.startswith("u_dut/"))
    return "dut" if nd == len(cells) else ("harness" if nd == 0 else "mixed")


# ------------------------------------------------------------- self-checks

def check_g1(dump, ebc, feat_db, mask_db, ppips, cidx, keep_tile):
    """WP6-A check_g1 over the dump's pips whose tile passes keep_tile."""
    skipped, by_type = Counter(), Counter()
    no_feature = unmapped = outside_mask = agree = disagree = 0
    examples, disag_by_switch = [], Counter()
    seen, distinct = set(), Counter()     # D021 item 2: a pip listed under several net names counts once
    for net, tile, tt_tok, src, _arrow, dst in dump.pips:
        if not keep_tile(tile):
            continue
        first = (tile, tt_tok, src, dst) not in seen
        seen.add((tile, tt_tok, src, dst))
        if first:
            distinct["pips"] += 1
        tt = tt_tok.lower()
        by_type[tt_tok] += 1
        fname = f"{tt_tok}.{dst}.{src}"
        pp = ppips.get(tt, {})
        if fname in pp:
            skipped[pp[fname]] += 1
            continue
        bits = feat_db.get(tt, {}).get(fname)
        if not bits:
            no_feature += 1
            continue
        if mask_db.get(tt) and not all((fr, b) in mask_db[tt] for fr, b, _ in bits):
            outside_mask += 1             # only where a mask file exists (there is none for INT tiles)
        locs = []
        for fr, b, pos in bits:
            loc = cidx.resolve(tile, fr, b)
            if loc is None:
                locs = None
                break
            locs.append((loc, pos))
        if locs is None:
            unmapped += 1
            continue
        bad = [(la, wd, lsb, pos) for (la, wd, lsb), pos in locs if ebc.bit(la, wd, lsb) != (1 if pos else 0)]
        if first:
            distinct["with_feature"] += 1
            distinct["disagree" if bad else "agree"] += 1
        if bad:
            disagree += 1
            disag_by_switch[f"{tt_tok}.{re.sub(r'[0-9]+$', '', dst)}"] += 1
            if len(examples) < 50:
                examples.append({"net": net, "pip": f"{tile}/{tt_tok}.{src}->{dst}", "feature": fname,
                                 "mismatch_bits": bad[:8]})
        else:
            agree += 1
    tot = agree + disagree
    frac = agree / tot if tot else 0.0
    dtot = distinct["with_feature"]
    dfrac = distinct["agree"] / dtot if dtot else 0.0
    return {"pips_total": sum(by_type.values()), "pips_by_tile_type": dict(sorted(by_type.items())),
            "skipped_ppips": dict(sorted(skipped.items())), "no_feature": no_feature,
            "feature_bits_outside_mask": outside_mask,
            "mask_files_missing": sorted(t for t in by_type if not mask_db.get(t.lower())),
            "unmapped_tile": unmapped,
            "with_feature": tot, "agree": agree, "disagree": disagree, "agree_frac": round(frac, 6),
            "distinct": {"note": "D021 item 2: the rows above count pip rows; hierarchical constant nets list "
                                 "the same pip under several names. These count each pip once.",
                         "pips": distinct["pips"], "with_feature": dtot, "agree": distinct["agree"],
                         "disagree": distinct["disagree"], "agree_frac": round(dfrac, 6)},
            "gate": G1_GATE, "gate_rule": "agree_frac >= gate for pip rows (as WP6-A) and for distinct pips",
            "verdict": "pass" if tot and frac >= G1_GATE and dtot and dfrac >= G1_GATE else "fail",
            "disagree_by_switch": disag_by_switch.most_common(40), "disagree_examples": examples}


def init_locs(cidx, feat_db, tile, stype, idx, letter):
    tile_kind = tile.rsplit("_X", 1)[0]
    out = []
    for k in range(64):
        toks = feat_db.get(tile_kind.lower(), {}).get(f"{tile_kind}.{stype}_X{idx}.{letter}LUT.INIT[{k:02d}]")
        if not toks or not toks[0][2]:
            return None
        loc = cidx.resolve(tile, toks[0][0], toks[0][1])
        if loc is None:
            return None
        out.append(loc)
    return out


def check_g2(dump, ebc, feat_db, cidx, keep_tile):
    """WP6-A check_g2 (author ruling 2026-10-16) plus G2p (pairs / lone 5LUTs, report only)."""
    g2 = Counter()
    a6 = {"vcc_tied": 0, "no_driver": 0, "other": 0, "other_cells": []}
    dis2, dis2p = [], []
    g2p = Counter()
    sites_done = set()
    for cell, (ref, site, stype, pos, tile) in sorted(dump.cells.items()):
        if not ref.startswith("LUT") or not keep_tile(tile):
            continue
        g2["luts_total"] += 1
        letter = pos[0]
        if pos.endswith("5LUT") or (site, letter + "5LUT") in dump.on_bel:
            # G2p: one record per (site, letter)
            if (site, letter) in sites_done:
                continue
            sites_done.add((site, letter))
            c6 = dump.on_bel.get((site, letter + "6LUT"))
            c5 = dump.on_bel.get((site, letter + "5LUT"))
            idx = dump.site_idx.get((tile, site))
            locs = None if idx is None else init_locs(cidx, feat_db, tile, stype, idx, letter)
            if locs is None:
                g2p["excluded_no_location"] += 1
                continue
            judged, exp = [], {}
            ph5 = lut_phys(*dump.luts.get(c5, ("", ""))) if c5 else None
            ph6 = lut_phys(*dump.luts.get(c6, ("", ""))) if c6 else None
            if (c5 and ph5 is None) or (c6 and ph6 is None):
                g2p["excluded_init_unparsed"] += 1
                continue
            if ph6 and ph6[1]:
                g2p["pair_6lut_uses_a6"] += 1      # fractured LUT with A6 in use: not expected
            if ph5:
                for k in range(32):
                    exp[k] = ph5[0][k]
            if ph6:
                for k in range(32, 64):
                    exp[k] = ph6[0][k]
            kind = "pair" if (c5 and c6) else "lone_5lut"
            g2p[kind + "_comparable"] += 1
            bad = [(k, exp[k], ebc.bit(*locs[k])) for k in sorted(exp) if ebc.bit(*locs[k]) != exp[k]]
            if bad:
                g2p[kind + "_disagree"] += 1
                if len(dis2p) < 50:
                    dis2p.append({"site": site, "letter": letter, "lut6": c6, "lut5": c5,
                                  "bad_bits": bad[:16]})
            else:
                g2p[kind + "_agree"] += 1
            continue
        if not pos.endswith("6LUT"):
            g2["excluded_not_on_6lut"] += 1
            continue
        idx = dump.site_idx.get((tile, site))
        locs = None if idx is None else init_locs(cidx, feat_db, tile, stype, idx, letter)
        ph = lut_phys(*dump.luts.get(cell, ("", "")))
        if locs is None or ph is None:
            g2["excluded_feature_missing"] += 1
            continue
        phys, has_a6, _pins = ph
        g2["comparable"] += 1
        judged = range(64) if has_a6 else range(32, 64)
        bad = [(k, phys[k], ebc.bit(*locs[k])) for k in judged if ebc.bit(*locs[k]) != phys[k]]
        if not has_a6:
            net6 = dump.lutpins.get(cell, {}).get(6)
            if net6 is not None and net6.endswith("<const1>"):
                a6["vcc_tied"] += 1
            elif net6 in ("", None):
                a6["no_driver"] += 1
            else:
                a6["other"] += 1
                if len(a6["other_cells"]) < 100:
                    a6["other_cells"].append({"cell": cell, "a6_net": net6})
            if any(ebc.bit(*locs[k]) != phys[k] for k in range(32)):
                g2["no_a6_low_half_divergent_unjudged"] += 1
        if bad:
            g2["disagree"] += 1
            if len(dis2) < 50:
                dis2.append({"cell": cell, "site": site, "bel": pos, "has_a6_pin": has_a6,
                             "bad_bits": bad[:16]})
        else:
            g2["agree"] += 1
            g2["agree_with_a6_pin" if has_a6 else "agree_without_a6_pin"] += 1
    comp = g2["comparable"]
    frac = g2["agree"] / comp if comp else 0.0
    g2r = dict(sorted(g2.items()))
    g2r.update({"agree_frac": round(frac, 6), "a6_pin_audit": a6,
                "criterion": "WP6-A author ruling 2026-10-16: A6-pinned LUTs judge INIT[0..63]; "
                             "no-A6 LUTs judge INIT[32..63] and must have A6 VCC-tied or undriven",
                "gate": "100% of comparable agree on judged bits; A6 audit clean",
                "verdict": "pass" if comp and frac == 1.0 and a6["other"] == 0 else "fail",
                "disagree_cells": dis2})
    g2pr = dict(sorted(g2p.items()))
    g2pr.update({"criterion": "report only (new, D019): INIT[0..31] = 5LUT cell, INIT[32..63] = 6LUT cell",
                 "disagree_cells": dis2p})
    return g2r, g2pr


# ------------------------------------------------------------- slice model (D026)
#
# Which output of a LUT position reads which INIT bit is decided from the healthy configuration of
# the slice, not from the cells alone (D021 item 1).  Sources:
#  - cells on the BELs (dump CELL rows);
#  - routing into the site pins, from the CLB-tile pips of the dump.  Site-pin wire prefix: X0 (lower
#    site X) = CLBLL_LL_ / CLBLM_M_, X1 = CLBLL_L_ / CLBLM_L_ (c5e10004: all 1792 LUT-cell pins with a
#    net land on the predicted wire);
#  - slice mux settings decoded from the .ebc with the bit-table features (a feature is on when all
#    its bits read as listed).  Semantics used:
#      CARRY4.<L>CY0 on  -> carry DI<j> from O5 (else from <L>X).  Project X-Ray "clb-ncy0 Fuzzer" page
#                           (NCY0 = 0 selects NX, = 1 selects O5); on c5e10004 also every lone 5LUT cell
#                           sits on a CY0-on position and has no other consumer (D026);
#      <L>FFMUX.O5/O6/XOR/CY, <L>OUTMUX.O5/O6/XOR/CY -> FF D / <L>MUX output from that source;
#      <L>5FFMUX.IN_A -> 5FF D from O5, IN_B -> from <L>X (c5e10004: IN_B 5FFs register the AX net).
# Consumers of a LUT position:
#   O6: a 6LUT cell; CARRY4 S<j> (hard-wired); the FF (FFMUX.O6); <L>MUX (OUTMUX.O6, pin routed);
#       the <L> site pin (routed)
#   O5: a 5LUT cell; CARRY4 DI<j> (CY0 on); the FF (FFMUX.O5); the 5FF (5FFMUX.IN_A); <L>MUX (OUTMUX.O5)
# A CARRY4 consumer is "live" when a carry output that it can reach is used: S<j> reaches O<j>, CO<j..3>
# and O<j+1..3>; DI<j> reaches CO<j..3> and O<j+1..3>.  O<i> is used through FFMUX / OUTMUX .XOR, CO<i>
# through .CY, CO3 also through a routed COUT.
# Labels per INIT bit k:
#   reads (structural, generalises D019): O6 reads its half (A6 carrying a signal: all 64; A6 tied 0:
#         INIT[0..31]; A6 tied 1 or undriven: INIT[32..63]); O5 reads INIT[0..31] when it has a consumer.
#         Otherwise unread_low_half / unread_high_half / unread_no_consumer.
#   reach (report only; assumption: an undriven LUT pin reads 1, stage-0 report 2.4 item 3, to be
#         measured in the mapping calibration): k is an address that a live consumer can select, given
#         the pins that carry a signal and the pins tied to a constant.

SITE_PIN_PREFIX = {("CLBLL", 0): "CLBLL_LL_", ("CLBLL", 1): "CLBLL_L_",
                   ("CLBLM", 0): "CLBLM_M_", ("CLBLM", 1): "CLBLM_L_"}
LETTERS = "ABCD"
FLOAT_READS = 1      # assumption for an undriven LUT pin (reach labels only)


class SliceModel:
    def __init__(self, dump, feat_db, cidx, ebc):
        self.dump, self.feat_db, self.cidx, self.ebc = dump, feat_db, cidx, ebc
        self._opts, self._sites, self._luts = {}, {}, {}

    # ---- bit-table features
    def feat_on(self, tile, fname):
        tk = tile.rsplit("_X", 1)[0]
        toks = self.feat_db.get(tk.lower(), {}).get(f"{tk}.{fname}")
        if not toks:
            return None
        for fr, b, pos in toks:
            loc = self.cidx.resolve(tile, fr, b)
            if loc is None:
                return None
            if self.ebc.bit(*loc) != (1 if pos else 0):
                return False
        return True

    def mux(self, tile, stype, idx, name):
        tk = tile.rsplit("_X", 1)[0]
        key = (tk, stype, idx, name)
        if key not in self._opts:
            pre = f"{tk}.{stype}_X{idx}.{name}."
            self._opts[key] = sorted(f[len(pre):] for f in self.feat_db.get(tk.lower(), {}) if f.startswith(pre))
        return {o for o in self._opts[key] if self.feat_on(tile, f"{stype}_X{idx}.{name}.{o}")}

    # ---- routing at the site pins
    def wire(self, tile, idx, pin):
        return SITE_PIN_PREFIX[(tile.split("_")[0], idx)] + pin

    def pin_state(self, tile, idx, pin):
        """'sig', 'c0', 'c1', 'float' (no pip into the site pin) or 'mixed'; and the nets."""
        nets = self.dump.dst_occ.get((tile, self.wire(tile, idx, pin)), set())
        if not nets:
            return "float", []
        vals = {self.dump.net_const(n) for n in nets}
        st = {frozenset([0]): "c0", frozenset([1]): "c1", frozenset([None]): "sig"}.get(frozenset(vals), "mixed")
        return st, sorted(nets)

    def out_routed(self, tile, idx, pin):
        return (tile, self.wire(tile, idx, pin)) in self.dump.src_occ

    # ---- one slice
    def site(self, tile, stype, idx):
        key = (tile, stype, idx)
        if key in self._sites:
            return self._sites[key]
        d = self.dump
        site = d.site_of.get((tile, idx))
        cells = dict(d.by_site.get(site, [])) if site else {}
        carry = cells.get("CARRY4")
        cy0, ffm, ff5m, outm, xmux = {}, {}, {}, {}, {}
        o_used, co_used = [False] * 4, [False] * 4
        for j, L in enumerate(LETTERS):
            cy0[L] = bool(carry) and bool(self.feat_on(tile, f"{stype}_X{idx}.CARRY4.{L}CY0"))
            ffm[L] = self.mux(tile, stype, idx, L + "FFMUX") if (L + "FF") in cells else set()
            ff5m[L] = self.mux(tile, stype, idx, L + "5FFMUX") if (L + "5FF") in cells else set()
            xmux[L] = self.out_routed(tile, idx, L + "MUX")
            outm[L] = self.mux(tile, stype, idx, L + "OUTMUX") if xmux[L] else set()
            o_used[j] = "XOR" in ffm[L] or "XOR" in outm[L]
            co_used[j] = "CY" in ffm[L] or "CY" in outm[L]
        cout = bool(carry) and self.out_routed(tile, idx, "COUT")
        co_used[3] = co_used[3] or cout
        s_live = [bool(carry) and (o_used[j] or any(co_used[j:]) or any(o_used[j + 1:])) for j in range(4)]
        di_live = [bool(carry) and (any(co_used[j:]) or any(o_used[j + 1:])) for j in range(4)]
        self._sites[key] = r = {"site": site, "cells": cells, "carry": carry, "cy0": cy0, "ffmux": ffm,
                                "ff5mux": ff5m, "outmux": outm, "xmux_routed": xmux, "cout": cout,
                                "o_used": o_used, "co_used": co_used, "s_live": s_live, "di_live": di_live}
        return r

    # ---- one LUT position
    def lut(self, tile, stype, idx, letter):
        key = (tile, stype, idx, letter)
        if key in self._luts:
            return self._luts[key]
        s = self.site(tile, stype, idx)
        cells, j = s["cells"], LETTERS.index(letter)
        c6, c5 = cells.get(letter + "6LUT"), cells.get(letter + "5LUT")
        ff, ff5 = cells.get(letter + "FF"), cells.get(letter + "5FF")
        o6, o5 = [], []          # (tag, live, consumer cell or None)
        if c6:
            o6.append(("cell", True, c6))
        if s["carry"]:
            o6.append(("S%d" % j, s["s_live"][j], s["carry"]))
        if "O6" in s["ffmux"][letter]:
            o6.append(("FF", True, ff))
        if "O6" in s["outmux"][letter]:
            o6.append(("MUX", True, None))
        if self.out_routed(tile, idx, letter):
            o6.append(("pin", True, None))
        if c5:
            o5.append(("cell", True, c5))
        if s["cy0"][letter]:
            o5.append(("DI%d" % j, s["di_live"][j], s["carry"]))
        if "O5" in s["ffmux"][letter]:
            o5.append(("FF", True, ff))
        if "IN_A" in s["ff5mux"][letter]:
            o5.append(("5FF", True, ff5))
        if "O5" in s["outmux"][letter]:
            o5.append(("MUX", True, None))
        pins, pin_nets = {}, {}
        for p in range(1, 7):
            pins[p], pin_nets[p] = self.pin_state(tile, idx, f"{letter}{p}")
        if FLOAT_READS != 1:
            raise SystemExit("FLOAT_READS must be 1 (assumption recorded in D026)")
        allowed = {p: ((0, 1) if pins[p] in ("sig", "mixed") else (0,) if pins[p] == "c0" else (1,))
                   for p in pins}
        a6 = pins[6]
        half6 = set(range(64)) if a6 in ("sig", "mixed") else set(range(32)) if a6 == "c0" else set(range(32, 64))
        addr6 = {k for k in range(64) if all(((k >> (p - 1)) & 1) in allowed[p] for p in range(1, 7))}
        addr5 = {k for k in range(32) if all(((k >> (p - 1)) & 1) in allowed[p] for p in range(1, 6))}
        live6 = any(lv for _t, lv, _c in o6)
        live5 = any(lv for _t, lv, _c in o5)
        init = None
        locs = init_locs(self.cidx, self.feat_db, tile, stype, idx, letter)
        if locs is not None:
            init = sum(self.ebc.bit(*locs[k]) << k for k in range(64))

        def nonconst(ks):
            return len({(init >> k) & 1 for k in ks}) > 1

        if c6 and c5:
            kind = "pair"
        elif c6:
            kind = "cell6"
        elif c5:
            kind = "cell5"
        elif not (o6 or o5):
            kind = "no_consumer"
        elif init is None:
            kind = "no_init"
        elif (o6 and nonconst(addr6 & half6)) or (o5 and nonconst(addr5)):
            kind = "route_thru"
        else:
            kind = "const"
        reads, reach, objs_for = [], [], []
        cell_objs = [x for x in (c6, c5) if x]          # v1 order: 6LUT cell, then 5LUT cell
        for k in range(64):
            r = []
            if o6 and k in half6:
                r.append("O6")
            if o5 and k < 32:
                r.append("O5")
            if r:
                rd = "+".join(r)
            elif not (o6 or o5):
                rd = "unread_no_consumer"
            elif k < 32:
                rd = "unread_low_half"
            else:
                rd = "unread_high_half"
            reads.append(rd)
            rr = []
            if live6 and k in addr6:
                rr.append("O6")
            if live5 and k in addr5:
                rr.append("O5")
            reach.append("+".join(rr) or "none")
            # objects: the cells on the BEL; for an output without a cell of its own, its consumer cells
            extra = set()
            for tag, src in (("O6", o6), ("O5", o5)):
                if tag in r and not any(t == "cell" for t, _lv, _c in src):
                    extra |= {c for _t, _lv, c in src if c}
            objs_for.append(cell_objs + sorted(extra - set(cell_objs)))
        # G3 (report only): the configured function of each read output must not depend on a pin
        # that carries nothing (an undriven pin) -- checks the pin reading and the prefix rule
        g3 = None
        if init is not None and (o6 or o5):
            floating = [p for p in range(1, 7) if pins[p] == "float"]
            bad = []
            # only the half an output reads is checked: flipping the pin that picks the half leaves it
            for tag, ks, pmax in (("O6", sorted(half6) if o6 else [], 6), ("O5", list(range(32)) if o5 else [], 5)):
                kset = set(ks)
                for p in floating:
                    if p > pmax:
                        continue
                    if any(((init >> k) & 1) != ((init >> (k ^ (1 << (p - 1)))) & 1)
                           for k in ks if (k ^ (1 << (p - 1))) in kset):
                        bad.append("%s:A%d" % (tag, p))
            g3 = bad
        self._luts[key] = r = {
            "site": s["site"], "letter": letter, "kind": kind, "c6": c6, "c5": c5,
            "o6": [(t, lv) for t, lv, _c in o6], "o5": [(t, lv) for t, lv, _c in o5],
            "pins": pins, "pin_nets": pin_nets, "init": init, "reads": reads, "reach": reach,
            "objs_for": objs_for, "g3_float_dependence": g3,
            "consumer_cells": sorted({c for _t, _lv, c in o6 + o5 if c and c not in cell_objs})}
        return r

    @staticmethod
    def fmt_consumers(lm):
        def one(lst):
            return "|".join(t + ("" if lv else "(dead)") for t, lv in lst) or "-"
        return "o6:%s;o5:%s" % (one(lm["o6"]), one(lm["o5"]))

    @staticmethod
    def fmt_pins(lm):
        return ",".join("A%d:%s" % (p, lm["pins"][p]) for p in range(1, 7))


# ------------------------------------------------------------- census

def run(a):
    t0 = time.time()
    fails = []
    _raw, cols, lo = bm.load_frame_table()
    dead = set(int(x) for x in (_raw.get("dead_lfas") or []))
    say("frame_table", bm.FTAB.relative_to(bm.REPO).as_posix(), bm.FTAB_SHA256)
    dump = Dump(a.dump)
    # regions may name several clock regions (the TMR DUT spans four, spec
    # docs/tmr_baseline/TMR工程方案_v0.md §2.2).  With a single region every expression
    # below reduces to the V2 form, so single-region censuses are unchanged.
    regions = dump.meta.get("regions", "X0Y1").split()
    region = regions[0]
    reg_set = set(regions)
    rows_set = {int(r[-1]) for r in regions}
    multi_region = len(regions) > 1
    region_cols = [c for c in cols if c["clock_region"] in reg_set]
    region_las = set()
    for c in region_cols:
        region_las.update(range(c["frame_lo"], c["frame_hi"] + 1))

    # ---- bitstream files
    src = {}
    if a.frames:
        fmeta, ebd_frames, ebc_frames = read_frames(a.frames)
        src = {"mode": "frames_extract", "frames_file": str(a.frames),
               "frames_sha256": bm.sha256_file(a.frames), "extract_meta": fmeta}
        pop = None
    else:
        sha_d, sha_c = bm.sha256_file(a.ebd), bm.sha256_file(a.ebc)
        src = {"mode": "full_files", "ebd": str(a.ebd), "ebd_sha256": sha_d, "ebc": str(a.ebc), "ebc_sha256": sha_c}
        say("ebd_sha256", sha_d)
        say("ebc_sha256", sha_c)
        if a.expect_ebd_sha256 and sha_d != a.expect_ebd_sha256:
            fails.append("ebd_sha256")
        if a.expect_ebc_sha256 and sha_c != a.expect_ebc_sha256:
            fails.append("ebc_sha256")
        D = read_bitfile(a.ebd, region_las, popcount=True)
        C = read_bitfile(a.ebc, region_las)
        for nm, X in (("ebd", D), ("ebc", C)):
            hb = header_bits(X["header"])
            say(nm, "frames", X["n_frames"], "words", X["n_words"], "header_bits", hb)
            src[nm + "_header"] = X["header"]
            src[nm + "_frames"] = X["n_frames"]
            if hb != X["n_words"] * 32:
                fails.append(nm + "_header_bits")
        if D["n_frames"] != C["n_frames"]:
            fails.append("ebd_ebc_frame_count")
        ebd_frames, ebc_frames, pop = D["frames"], C["frames"], D["pop"]
        miss = sorted(region_las - set(ebd_frames))
        if miss:
            fails.append("region_frames_missing")
    ebd = Bits(ebd_frames, "ebd")
    ebc = Bits(ebc_frames, "ebc")

    # ---- DUT columns: dump vs expectation vs frame table
    dlist = dump.meta.get("dut_column_list", "").split()
    say("dut_column_list", " ".join(dlist))
    if a.expect_columns and dlist != a.expect_columns.split():
        fails.append("dut_columns_differ_from_expected")
    clb_kind_of_rx = {}
    for (tile, _i), _s in dump.site_of.items():
        m = re.match(r"^(CLBL[LM]_[LR])_X(\d+)Y(\d+)$", tile)
        if m:
            clb_kind_of_rx.setdefault((int(m.group(3)) // 50, int(m.group(2))), set()).add(m.group(1))
    dut_cols = []
    for k in dlist:
        yr, x = (int(v) for v in k.split(":"))
        cands = [c for c in cols if int(c["clock_region"][-1]) == yr and int(c["tile_x"]) == x]
        ok = (len(cands) == 1 and yr in rows_set and cands[0]["tile_kind"].startswith(("CLBLL", "CLBLM"))
              and cands[0]["n_minors"] == 36 and cands[0]["clock_region"] in reg_set
              and clb_kind_of_rx.get((yr, x)) == {cands[0]["tile_kind"]}
              and not any(cands[0]["frame_lo"] <= d <= cands[0]["frame_hi"] for d in dead))
        if not ok:
            fails.append("dut_column_not_clean:" + k)
            continue
        dut_cols.append(cands[0])
    # (clock-region row, tile_x) of every DUT column; a pip tile maps to the same key
    dut_keys = {(int(c["clock_region"][-1]), int(c["tile_x"])) for c in dut_cols}

    def in_dut_cols(tile):
        m = PIP_TILE_RE.match(tile)
        if not m:
            return False
        row, x = int(m.group(4)) // 50, int(m.group(3))
        return row in rows_set and (row, x) in dut_keys

    # ---- bit tables
    db = bm.load_db()
    feat_db, mask_db = load_feature_db()
    ppips = load_ppips()
    cidx = ColumnIndex(cols)

    def lut_mode(tile, stype, idx, letter):
        """'ram' / 'srl' / 'logic' from the .ebc mode bits of a SLICEM LUT."""
        if stype != "SLICEM":
            return "logic"
        tk = tile.rsplit("_X", 1)[0]
        mode = "logic"
        for f, nm in ((f"{tk}.SLICEM_X{idx}.{letter}LUT.RAM", "ram"), (f"{tk}.SLICEM_X{idx}.{letter}LUT.SRL", "srl")):
            toks = feat_db.get(tk.lower(), {}).get(f)
            if not toks:
                continue
            vals = []
            for fr, b, pos in toks:
                loc = cidx.resolve(tile, fr, b)
                vals.append(None if loc is None else (ebc.bit(*loc) == (1 if pos else 0)))
            if vals and all(vals):
                mode = nm
        return mode

    # ---- columns outside the population that carry DUT routing (reported, not in the denominator)
    route_keys = set()
    for net, tile, _tt, _s, _ar, _d in dump.pips:
        m = PIP_TILE_RE.match(tile)
        if m:
            row, x = int(m.group(4)) // 50, int(m.group(3))
            if row in rows_set and (row, x) not in dut_keys \
                    and dump.net_category(net).startswith(("dut", "iface")):
                route_keys.add((row, x))
    route_cols = [c for c in region_cols
                  if (int(c["clock_region"][-1]), int(c["tile_x"])) in route_keys and c not in dut_cols]

    # ---- classify every essential bit of the DUT columns (population) and of the routing columns
    rows, n_class, n_cat = [], Counter(), Counter()
    by_class_cat, by_class_iter, by_col = Counter(), Counter(), Counter()
    lut_reads, unknown_reason, multi = Counter(), Counter(), 0
    out_class, out_class_cat = Counter(), Counter()
    mode_bits = Counter()
    mode_cache = {}
    sm = SliceModel(dump, feat_db, cidx, ebc)
    lut_reach, lut_keys, reattrib, iter_mult = Counter(), set(), Counter(), Counter()
    tiers = [(c, "dut_columns") for c in dut_cols] + [(c, "dut_routing_only") for c in route_cols]
    for c, tier in sorted(tiers, key=lambda t: t[0]["frame_lo"]):
        for la in range(c["frame_lo"], c["frame_hi"] + 1):
            fw = ebd_frames[la]
            for wd in range(WPW):
                w = fw[wd]
                while w:
                    b = (w & -w).bit_length() - 1
                    w &= w - 1
                    r = bm.map_bit(cols, lo, db, la, wd, b)
                    classes = sorted({h[4] for h in r["hits"]})
                    reason, feats, objs, cat, iters = "", "", [], "", set()
                    lutf = [""] * 6      # lut_bit, lut_kind, reads, reach, lut_pins, lut_consumers
                    tiles = sorted({h[0] for h in r["hits"]})
                    if r["status"] == "ecc_or_outside":
                        cls, reason = "unknown", ("word50" if wd == bm.ECC_WORD else "outside_minor")
                    elif not r["hits"]:
                        cls, reason = "unknown", "no_feature"
                    elif len(classes) > 1:
                        cls, reason = "multi:" + "+".join(classes), "multi_class"
                        multi += 1
                    else:
                        cls = classes[0]
                    if cls == "routing":
                        dsts = defaultdict(list)
                        for tile, tt, f, pos, _k in r["hits"]:
                            _tt, dst, srcw = f.split(".", 2)
                            dsts[(tile, dst)].append(("" if pos else "!") + srcw)
                        feats = ";".join("%s<%s" % (dst, "|".join(sorted(s))) for (_t, dst), s in sorted(dsts.items()))
                        nets = sorted(set().union(*[dump.dst_occ.get(k, set()) for k in dsts]))
                        objs = nets
                        cats = sorted({dump.net_category(n) for n in nets})
                        cat = "+".join(cats) if cats else "unused"
                        for n in nets:
                            _ty, drv, lds = dump.nets.get(n, ("", [], []))
                            iters |= iters_of(drv + lds)
                    elif cls in ("lut_init", "clb_ff_mux", "carry4"):
                        feats = ";".join(("" if h[3] else "!") + h[2].split(".", 1)[1] for h in r["hits"])
                        tile, _tt, f0, _p, _k = r["hits"][0]
                        mm = bm.CLB_FEAT_RE.match(f0)
                        site = dump.site_of.get((tile, int(mm.group("ix")))) if mm else None
                        if cls == "lut_init":
                            mi = bm.INIT_RE.match(f0)
                            letter, k = mi.group("let"), int(mi.group("k"))
                            key = (tile, mi.group("st"), int(mi.group("ix")), letter)
                            if key not in mode_cache:
                                mode_cache[key] = lut_mode(*key)
                            if mode_cache[key] != "logic":
                                cls = "dynamic"
                            if site:
                                lm = sm.lut(*key)
                                rd, rc = lm["reads"][k], lm["reach"][k]
                                objs = lm["objs_for"][k]
                                lutf = ["%s%d" % (letter, k), lm["kind"], rd, rc, sm.fmt_pins(lm),
                                        sm.fmt_consumers(lm)]
                            else:
                                rd = rc = "no_site"
                                lutf = ["%s%d" % (letter, k), "no_site", rd, rc, "", ""]
                            if tier == "dut_columns":
                                lut_reads[rd] += 1
                                lut_reach[rc] += 1
                                lut_keys.add(key)
                        elif site:
                            rest = mm.group("rest")
                            if rest.startswith(("CARRY4.", "PRECYINIT.")):
                                objs = [cl for pos, cl in dump.by_site[site] if pos == "CARRY4"]
                            elif rest[0] in "ABCD" and rest[1:].startswith(("FF.", "5FF.", "FFMUX.", "5FFMUX.", "OUTMUX.", "LUT.")):
                                objs = [cl for pos, cl in dump.by_site[site] if pos.startswith(rest[0])]
                            else:
                                objs = [cl for pos, cl in dump.by_site[site]]
                            if not objs and rest[0] in "ABCD" and rest[1:].startswith(("OUTMUX.", "LUT.")):
                                # D021 item 1: a letter without cells whose LUT or output mux serves the slice
                                st_, ix_ = mm.group("st"), int(mm.group("ix"))
                                sl = sm.site(tile, st_, ix_)
                                lm = sm.lut(tile, st_, ix_, rest[0])
                                if rest[1:].startswith("OUTMUX.") and sl["xmux_routed"][rest[0]]:
                                    sel = sl["outmux"][rest[0]]
                                    if sel & {"CY", "XOR"} and sl["carry"]:
                                        objs = [sl["carry"]]
                                    elif sel & {"O5", "O6"}:
                                        objs = list(lm["consumer_cells"])
                                elif rest[1:].startswith("LUT.") and lm["kind"] in ("route_thru", "const"):
                                    objs = list(lm["consumer_cells"])
                                if objs and tier == "dut_columns":
                                    reattrib[rest[1:].split(".")[0]] += 1
                            objs = sorted(objs)
                        cat = side_of_cells(objs)
                        iters = iters_of(objs)
                    else:
                        cat = "none"
                    if tier == "dut_columns" and cls == "clb_ff_mux" and MODE_RE.search(feats):
                        mode_bits["essential"] += 1          # SLICEM RAM / SRL mode bits: static
                        mode_bits["set_in_ebc"] += ebc.bit(la, wd, b)   # all tokens are positive
                    if tier == "dut_columns":
                        if cls == "unknown":
                            unknown_reason[reason] += 1
                        n_class[cls] += 1
                        n_cat[cat] += 1
                        by_class_cat[(cls, cat)] += 1
                        for it in (sorted(iters) or ["-"]):
                            by_class_iter[(cls, it)] += 1
                        iter_mult[(cls, "0" if not iters else "1" if len(iters) == 1 else "2+")] += 1
                    else:
                        out_class[cls] += 1
                        out_class_cat[(cls, cat)] += 1
                    # sort key keeps the V2 order for digit/"top" labels and stays total
                    # (deterministic across PYTHONHASHSEED) for alpha labels such as the
                    # TMR "a5"/"v3" iteration tags
                    by_col[(int(c["clock_region"][-1]), int(c["tile_x"]), cls)] += 1
                    rows.append((tier, la, wd, b, bm.pack_sem_n(la, wd, b), int(c["tile_x"]),
                                 r.get("y", ""), r.get("minor", ""), cls, reason, ebc.bit(la, wd, b),
                                 ",".join(tiles), feats, ";".join(objs), cat,
                                 ",".join(sorted(iters, key=lambda s: (s == "top", int(s) if s.isdigit() else 0, s))),
                                 *lutf))
    total = sum(n_class.values())
    say("essential_bits_dut_columns", total)
    for k in bm.CLASSES:
        say("class", k, n_class.get(k, 0))
    if multi:
        say("class multi", multi)
    say("routing_only_columns", " ".join("%d:%d" % (int(c["clock_region"][-1]), c["tile_x"]) for c in route_cols) or "-",
        "essential_bits", sum(out_class.values()))
    say("slicem_mode_bits", mode_bits["essential"], "set_in_ebc", mode_bits["set_in_ebc"])
    # ---- LUT positions with essential INIT bits in the DUT columns (D026)
    pos_kind, pos_cons, g3 = Counter(), Counter(), Counter()
    g3_bad = []
    for key in sorted(lut_keys):
        lm = sm.lut(*key)
        pos_kind[lm["kind"]] += 1
        pos_cons[(lm["kind"], sm.fmt_consumers(lm))] += 1
        if lm["g3_float_dependence"] is None:
            g3["not_checked"] += 1
        elif lm["g3_float_dependence"]:
            g3["depends_on_undriven_pin"] += 1
            if len(g3_bad) < 50:
                g3_bad.append({"site": lm["site"], "letter": lm["letter"], "kind": lm["kind"],
                               "init": "%016x" % lm["init"], "pins": sm.fmt_pins(lm),
                               "consumers": sm.fmt_consumers(lm), "bad": lm["g3_float_dependence"]})
        else:
            g3["consistent"] += 1
    say("lut_positions", " ".join("%s %d" % kv for kv in sorted(pos_kind.items())))
    say("lut_init_reads", " ".join("%s %d" % kv for kv in sorted(lut_reads.items())))
    say("lut_init_reach_report", " ".join("%s %d" % kv for kv in sorted(lut_reach.items())))
    say("G3_report consistent", g3["consistent"], "/", g3["consistent"] + g3["depends_on_undriven_pin"],
        "not_checked", g3["not_checked"])
    if n_class.get("dynamic", 0):
        fails.append("dynamic_bits")
    foreign = sum(v for (cl, ca), v in by_class_cat.items() if "foreign" in ca)
    say("bits_on_foreign_nets", foreign)
    if foreign:
        fails.append("foreign_net_bits")
    if total == 0:
        fails.append("no_essential_bits")

    # ---- self-checks
    g1 = check_g1(dump, ebc, feat_db, mask_db, ppips, cidx, in_dut_cols)
    g1r = check_g1(dump, ebc, feat_db, mask_db, ppips, cidx,
                   lambda t: (PIP_TILE_RE.match(t) is not None
                              and int(PIP_TILE_RE.match(t).group(4)) // 50 in rows_set
                              and cidx.resolve(t, 0, 0) is not None))
    g2, g2p = check_g2(dump, ebc, feat_db, cidx, in_dut_cols)
    say("G1_dut_columns rows", g1["agree"], "/", g1["with_feature"], "distinct",
        g1["distinct"]["agree"], "/", g1["distinct"]["with_feature"], g1["verdict"])
    say("G1_region_report rows", g1r["agree"], "/", g1r["with_feature"], "distinct",
        g1r["distinct"]["agree"], "/", g1r["distinct"]["with_feature"], g1r["verdict"])
    say("G2_dut_columns", g2.get("agree", 0), "/", g2.get("comparable", 0), g2["verdict"],
        "a6_other", g2["a6_pin_audit"]["other"])
    say("G2p_report", json.dumps({k: v for k, v in g2p.items() if isinstance(v, int)}, sort_keys=True))
    if g1["verdict"] != "pass":
        fails.append("G1")
    if g2["verdict"] != "pass":
        fails.append("G2")

    # ---- DUT nets' pips outside the DUT columns (outside the population; reported)
    outside = Counter()
    for net, tile, tt, s, _ar, d in dump.pips:
        k = rc_key_of_tile(tile)
        cat = dump.net_category(net)
        if cat.startswith(("dut", "iface")) and k and not in_dut_cols(tile):
            outside[(cat, k)] += 1

    # ---- outputs
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    cols_hdr = ["population", "la", "wd", "bit", "sem_n", "tile_x", "y", "minor", "class", "reason", "ebc",
                "tiles", "features", "objects", "category", "iters",
                "lut_bit", "lut_kind", "reads", "reach", "lut_pins", "lut_consumers"]
    with gzip.GzipFile(out / "census_bits.tsv.gz", "wb", mtime=0) as gz:
        gz.write(("\t".join(cols_hdr) + "\n").encode())
        for r in rows:
            gz.write(("\t".join(str(x) for x in r) + "\n").encode())
    device = None
    if pop is not None:
        device = {"essential_total_excl_word50": sum(p[0] for p in pop),
                  "essential_word50": sum(p[1] for p in pop), "frames": len(pop)}
        covered = set()
        with open(out / "device_columns.tsv", "w", encoding="ascii", newline="\n") as f:
            f.write("clock_region\ttile_x\ttile_kind\tn_minors\tframe_lo\tframe_hi\tessential_excl_w50\t"
                    "essential_w50\tdut_column\n")
            for c in cols:
                e0 = e50 = 0
                for la in range(c["frame_lo"], c["frame_hi"] + 1):
                    if 0 <= la + 1 < len(pop):
                        e0 += pop[la + 1][0]
                        e50 += pop[la + 1][1]
                        covered.add(la + 1)
                f.write("%s\t%s\t%s\t%s\t%s\t%s\t%d\t%d\t%d\n" % (
                    c["clock_region"], c["tile_x"], c["tile_kind"], c["n_minors"], c["frame_lo"],
                    c["frame_hi"], e0, e50, 1 if c in dut_cols else 0))
            rest = [i for i in range(len(pop)) if i not in covered]
            f.write("-\t-\tno_column\t-\t-\t-\t%d\t%d\t0\n" % (sum(pop[i][0] for i in rest), sum(pop[i][1] for i in rest)))
        write_frames(out / "frames_region.tsv.gz", region_las, ebd_frames, ebc_frames,
                     {"region": " ".join(regions), "ebd_sha256": src.get("ebd_sha256"),
                      "ebc_sha256": src.get("ebc_sha256"),
                      "frame_table_sha256": bm.FTAB_SHA256, "format": "la, 101 ebd words, 101 ebc words (hex)"})
    # column key "row:x" of a frame-table column; single-region output keeps the V2 "row:x" form
    def col_key(c):
        return "%d:%d" % (int(c["clock_region"][-1]), c["tile_x"])

    def by_col_key(k):
        row, x, cls = k
        return ("%d:%d|%s" % (row, x, cls)) if multi_region else ("%d|%s" % (x, cls))

    summary = {
        "schema": "cordic_census/v2",
        "source": src, "dump_meta": dump.meta, "region": " ".join(regions),
        "dut_columns": [{"key": col_key(c), "clock_region": c["clock_region"],
                         "tile_x": c["tile_x"], "tile_kind": c["tile_kind"], "frame_lo": c["frame_lo"],
                         "frame_hi": c["frame_hi"]} for c in dut_cols],
        "essential_bits_dut_columns": total,
        "by_class": {k: n_class.get(k, 0) for k in bm.CLASSES} | {k: v for k, v in n_class.items() if k.startswith("multi")},
        "by_category": dict(sorted(n_cat.items())),
        "by_class_category": {"%s|%s" % k: v for k, v in sorted(by_class_cat.items())},
        "by_class_iteration": {"%s|%s" % k: v for k, v in sorted(by_class_iter.items())},
        "by_class_iteration_note": "a bit is counted once under every iteration it serves (shared nets "
                                   "serve several); the entries are usage counts and must not be summed "
                                   "into bit counts (D021 item 5); see iteration_multiplicity",
        "iteration_multiplicity": {"%s|%s" % k: v for k, v in sorted(iter_mult.items())},
        "by_column_class": {by_col_key(k): v for k, v in sorted(by_col.items())},
        "lut_init_reads": dict(sorted(lut_reads.items())),
        "lut_init_reads_note": "D026: from the slice configuration (consumers of O6 / O5: cells, CARRY4 "
                               "S / DI, FF / 5FF / output muxes, routed pins), A6 pin state picks the O6 "
                               "half; replaces the cell-only labels of v1 (D019)",
        "lut_init_reach_report": dict(sorted(lut_reach.items())),
        "lut_init_reach_note": "report only: addresses a live consumer can select given pins that carry a "
                               "signal or a constant; ASSUMES an undriven LUT pin reads 1 (stage-0 report "
                               "2.4 item 3; to be measured in the mapping calibration)",
        "lut_positions": {"by_kind": dict(sorted(pos_kind.items())),
                          "by_kind_consumers": {"%s|%s" % k: v for k, v in sorted(pos_cons.items())}},
        "slice_bits_reattributed": dict(sorted(reattrib.items())),
        "slice_decode_semantics": "CARRY4.<L>CY0 on = carry DI from O5 (prjxray clb-ncy0 fuzzer; D026); 5FFMUX.IN_A = O5, "
                                  "IN_B = <L>X; FFMUX / OUTMUX option names as in the bit tables",
        "slicem_mode_bits": {"note": "essential *LUT.RAM / SRL / SMALL and WA7USED / WA8USED bits (class "
                                     "clb_ff_mux, static); set_in_ebc > 0 would mean a LUT in RAM / SRL mode",
                             "essential": mode_bits["essential"], "set_in_ebc": mode_bits["set_in_ebc"]},
        "unknown_reason": dict(sorted(unknown_reason.items())),
        "multi_class_bits": multi,
        "bits_on_foreign_nets": foreign,
        "dut_net_pips_outside_dut_columns": {"%s|%s" % k: v for k, v in sorted(outside.items())},
        "routing_only_columns": {
            "note": "region columns without DUT cells whose INT tiles carry DUT or interface pips; "
                    "outside the population of plan V2 2.3 (DUT frame columns by cells, as the region "
                    "check); kept out of the population by the author's decision (D022), reported only",
            "columns": [{"key": col_key(c), "tile_kind": c["tile_kind"],
                         "n_minors": c["n_minors"], "frame_lo": c["frame_lo"], "frame_hi": c["frame_hi"]}
                        for c in route_cols],
            "essential_bits": sum(out_class.values()),
            "by_class": dict(sorted(out_class.items())),
            "by_class_category": {"%s|%s" % k: v for k, v in sorted(out_class_cat.items())}},
        "device": device,
        "judgement": {"fails": fails, "verdict": "ok" if not fails else "FAIL"},
        "python": sys.version.split()[0], "seconds": round(time.time() - t0, 1),
        "census_py_sha256": bm.sha256_file(Path(__file__)), "bitmap_py_sha256": bm.sha256_file(Path(bm.__file__)),
    }
    g3r = dict(sorted(g3.items()))
    g3r.update({"criterion": "report only (new, D026): the configured function of every read LUT output "
                             "does not depend on a pin with no routing into it (checks the site-pin reading "
                             "and the prefix rule of the slice model)",
                "examples": g3_bad})
    # LF on every platform (D021 item 4)
    (out / "census_summary.json").write_text(json.dumps(summary, indent=1, sort_keys=False) + "\n",
                                             encoding="utf-8", newline="\n")
    (out / "selfcheck.json").write_text(json.dumps({"G1_dut_columns": g1, "G1_region_report": g1r,
                                                    "G2_dut_columns": g2, "G2p_report": g2p,
                                                    "G3_report": g3r}, indent=1) + "\n",
                                        encoding="utf-8", newline="\n")
    if device:
        say("device_essential_excl_word50", device["essential_total_excl_word50"], "word50", device["essential_word50"])
    say("done", "ok" if not fails else "FAIL " + ",".join(fails))
    return 0 if not fails else 1


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--ebd", type=Path)
    ap.add_argument("--ebc", type=Path)
    ap.add_argument("--frames", type=Path, help="frames_region.tsv.gz of an earlier full run")
    ap.add_argument("--dump", type=Path, required=True)
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--expect-ebd-sha256")
    ap.add_argument("--expect-ebc-sha256")
    ap.add_argument("--expect-columns")
    a = ap.parse_args(argv)
    if not a.frames and not (a.ebd and a.ebc):
        ap.error("give --ebd and --ebc, or --frames")
    return run(a)


if __name__ == "__main__":
    sys.exit(main())

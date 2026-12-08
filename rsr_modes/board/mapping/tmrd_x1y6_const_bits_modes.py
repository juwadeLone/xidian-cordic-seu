"""TMR-HV-D (modes_board): constant-net routing bits in the observer's X1Y6 columns (multi-fault session, D-record of task 20261126-tc-census).

Why: in the d3 census the observer's constant nets u_dut/u_obs/<const0>/<const1> are aliases of the
global constant nets, so every constant routing bit carries both the observer pseudo-net and the other
constant aliases.  Such bits keep the t3f constant-net joined label (board+shared+...), never tmr_diag.
In the X1Y6 columns (tile_x >= 50, clock-region row 6) only observer cells exist (Tc2-D region check:
tc2d_diag_foreign_cells 0), so the constant routing there feeds observer pins only.  The author accepted
and froze the d3 split as is (「接受并冻结」); phase A excludes these bits from sampling instead.

Input: census_bits.tsv.gz of task 20261126-tc-census (lab 334e28bc, campaigns/20261121-tmr-d3/results/census/).
Selection: population dut_columns, class routing, objects contain the observer constant pseudo-net
(u_dut/u_obs/~tap/u_dut/u_obs/<const0|1>), tile_x >= 50 and y // 50 == 6.
Checks: every selected bit also carries other objects, and every other object is a GROUND or POWER net
according to the NET rows of the same task's census_dump.pips.tsv.gz; the count is printed per (tile_x, y).
Output: one row per bit "sem_n la wd bit tile_x y" (TSV with header), sorted by sem_n.

Usage: python -I tc2d_x1y6_const_bits.py <census_bits.tsv.gz> <census_dump.pips.tsv.gz> <out.tsv>
"""
import gzip
import hashlib
import re
import sys
from collections import Counter

OBS_CONST = re.compile(r"^u_dut/u_obs/~tap/u_dut/u_obs/<const[01]>$")


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for blk in iter(lambda: f.read(1 << 20), b""):
            h.update(blk)
    return h.hexdigest()


def main(argv):
    src, dump, out = argv[1], argv[2], argv[3]
    print("input %s sha256 %s" % (src, sha256(src)))
    print("input %s sha256 %s" % (dump, sha256(dump)))
    ntype = {}
    opener = gzip.open if str(dump).endswith(".gz") else open
    with opener(dump, "rt") as f:
        for line in f:
            if line.startswith("NET\t"):
                p = line.split("\t", 3)
                ntype[p[1]] = p[2]
    rows, per_col, other_kinds = [], Counter(), Counter()
    ok = True
    with gzip.open(src, "rt") as f:
        hdr = f.readline().rstrip("\n").split("\t")
        ix = {k: i for i, k in enumerate(hdr)}
        for line in f:
            p = line.rstrip("\n").split("\t")
            if p[ix["population"]] != "dut_columns" or p[ix["class"]] != "routing":
                continue
            objs = [o for o in re.split(r"[;,]", p[ix["objects"]]) if o]
            if not any(OBS_CONST.match(o) for o in objs):
                continue
            tx, y = int(p[ix["tile_x"]]), int(p[ix["y"]])
            if tx < 50 or y // 50 != 6:
                continue
            others = [o for o in objs if not OBS_CONST.match(o)]
            if not others:
                ok = False
                print("NO_OTHER_OBJECT sem_n %s" % p[ix["sem_n"]])
            for o in others:
                t = ntype.get(o, "missing")
                other_kinds[t] += 1
                if t not in ("GROUND", "POWER"):
                    ok = False
                    print("NON_CONSTANT_OBJECT sem_n %s object %s type %s" % (p[ix["sem_n"]], o, t))
            rows.append((p[ix["sem_n"]], p[ix["la"]], p[ix["wd"]], p[ix["bit"]], tx, y))
            per_col[(tx, y)] += 1
    rows.sort()
    with open(out, "w", newline="\n") as g:
        g.write("sem_n\tla\twd\tbit\ttile_x\ty\n")
        for r in rows:
            g.write("%s\t%s\t%s\t%s\t%d\t%d\n" % r)
    for (tx, y), n in sorted(per_col.items()):
        print("tile_x %d y %d bits %d" % (tx, y, n))
    for k, n in sorted(other_kinds.items()):
        print("other_object_net_type %s %d" % (k, n))
    print("bits %d distinct_sem_n %d" % (len(rows), len({r[0] for r in rows})))
    print("TC2D_X1Y6_CONST %s" % ("ok" if ok and len(rows) == len({r[0] for r in rows}) else "FAIL"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))

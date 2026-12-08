#!/usr/bin/env python3
# model_bitscan.py — task 20261206-lab-rsr-modes-tmrtrim, A segment, method 3.
# Bit-accurate model scan: for each mode, evaluate R[0..12] bit values over
# ALL input vectors of the mode, report per-bit constancy.
#
# Usage: python3 model_bitscan.py <srcdir> <undecided.tsv> <out.tsv>
#   srcdir    : repo root containing rsr_modes/model and rsr_modes/sim/vectors_modes
#   undecided : undecided.tsv from classify_trim.py (PIN_NO_NET rows)
#   out.tsv   : mode boundary field bit constant value nvecs
#
# Boundary b corresponds to R[b]: R[0] = preprocess output, R[j+1] = stage j
# output (healthy mask=0 flow, iteration index = j, matching RTL stage J=j).

import sys, os
sys.path.insert(0, os.path.join(sys.argv[1], "rsr_modes", "model"))
import rsr_modes_ref as ref

def wrapv(v, w):
    return v & ((1 << w) - 1)

def main():
    srcdir, undec_path, out_path = sys.argv[1], sys.argv[2], sys.argv[3]
    # collect undecided bits per mode
    need = {}
    with open(undec_path) as f:
        next(f)
        for line in f:
            mode, b, fld, bit, reason, pin = line.rstrip("\n").split("\t")
            need.setdefault(mode, []).append((int(b), fld, int(bit)))

    W = {"x": ref.XY_W, "y": ref.XY_W, "z": ref.Z_W}
    outf = open(out_path, "w")
    outf.write("mode\tboundary\tfield\tbit\tconstant\tvalue\tnvecs\n")
    for mode, bits in sorted(need.items()):
        md = ref.MODES[mode]
        vpath = os.path.join(srcdir, "rsr_modes", "sim", "vectors_modes", f"{mode}_in.txt")
        # bitvalue accumulation: for each needed bit, OR and AND of values
        acc = {k: [0, 0] for k in bits}   # bit -> [or, and]
        nv = 0
        with open(vpath) as vf:
            for line in vf:
                line = line.strip()
                if not line:
                    continue
                xc, yc, zc = (int(t, 16) for t in line.split())
                x, y, z, fneg = ref.preprocess(mode, (xc, yc, zc))
                vals = {0: (x, y, z)}
                for j in range(12):
                    x, y, z = ref.stage_op(md, x, y, z, j)
                    vals[j + 1] = (x, y, z)
                fi = {"x": 0, "y": 1, "z": 2}
                for (b, fld, bit) in bits:
                    v = (vals[b][fi[fld]] >> bit) & 1
                    acc[(b, fld, bit)][0] |= v
                    acc[(b, fld, bit)][1] |= 1 - v
                nv += 1
        for (b, fld, bit) in bits:
            orv, nv0 = acc[(b, fld, bit)]
            const = "-" if (orv and nv0) else str(orv)
            outf.write(f"{mode}\t{b}\t{fld}\t{bit}\t{'yes' if const != '-' else 'no'}\t{const}\t{nv}\n")
    outf.close()

if __name__ == "__main__":
    main()

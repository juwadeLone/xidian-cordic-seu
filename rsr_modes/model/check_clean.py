"""Exception check for the injection table: for every A/Q case (and class-C CA/CQ case, mechanics A/Q) whose
outcome is 'clean', count the valid cycles in which the stuck value differs from the fault-free bit of that
field (with the same run, input stream and controller state, read before the fault is applied).  0 means the stuck value never changed anything, i.e.
'clean' is the correct outcome and not a missed detection.
Usage: python -I -B check_clean.py inject/<mode>_inject.tsv ...   Last line: CHECK_CLEAN <n> cases, <k> with 0."""
from __future__ import annotations

import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import inject_table as it  # noqa: E402
import rsr_modes_ref as m  # noqa: E402


def main():
    n = k = 0
    for p in sys.argv[1:]:
        for line in Path(p).read_text(encoding="utf-8").splitlines()[1:]:
            f = line.split("\t")
            if f[1] not in ("A", "Q", "CA", "CQ") or f[12] != "clean":
                continue
            mode, cls, name = f[0], f[1], f[2]
            parts = name.split()                       # "A st3 x[12]=1"
            j = int(parts[1][2:])
            fld = parts[2][0]
            bit = int(parts[2][2:parts[2].index("]")])
            val = int(parts[2][-1])
            fi = it.FIDX[fld]
            fn, rf = it.stage_case(cls[-1], j, fld, bit, val)
            vecs = it.stream(mode)
            dut = m.RsrModes(mode, dwell_fixed=0)
            kk = 0
            N = len(vecs) if vecs else 4096
            diff = 0
            for _ in range(int(f[3])):
                rdy = dut.ready(1)
                inp = (0, 0, kk) if vecs is None else vecs[kk]
                if cls[-1] == "Q":
                    r = dut.R[j + 1]
                    if r[4] and ((r[fi] >> bit) & 1) != val:
                        diff += 1
                    dut.step(1, inp, en=1, dwell=4, reg_fault=rf)
                else:
                    seen = []

                    def fn2(ctx, seen=seen):
                        def post_rot(R_next):
                            t = R_next[j + 1]
                            if t[4] and ((t[fi] >> bit) & 1) != val:
                                seen.append(1)
                            fn_ctx = {}
                            fn(fn_ctx)
                            fn_ctx["post_rot"](R_next)
                        ctx["post_rot"] = post_rot
                    dut.step(1, inp, en=1, dwell=4, fault_fn=fn2)
                    diff += len(seen)
                if rdy:
                    kk = (kk + 17) % N
            n += 1
            k += diff == 0
            print("%s\t%s\tvalid cycles where stuck value differs: %d" % (mode, name, diff), flush=True)
    print("CHECK_CLEAN %d cases, %d with 0" % (n, k))


if __name__ == "__main__":
    main()

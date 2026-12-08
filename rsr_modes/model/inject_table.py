"""P1 deliverable 4: protocol injection table of the six modes (scheme section 4 P1 item 4; P0 reply items 3-4).

Fault classes per mode:
  S  the 12 self-test cases of rsr4p_v2_ref (faults_v2.CASES), unchanged.
  A  per stage j = 0..12, adder output stuck-at: field f in {x, y, z}, bit BIT, value 0 / 1, forced on the
     stage's pre-register value R_next[j+1] every cycle.  For MU = 0 the x "adder output" is the d_x net
     (pass-through), DESIGN.md 3.1.
  Q  per stage j = 0..12, output register stuck-at: same fields / bit / values, forced on the register output
     R[j+1] as read every cycle (downstream stages, output selection, signatures).  With the v2 taps (default)
     A and Q reach every reader of R[j+1] identically, from one cycle apart; both are kept because the scheme
     lists both.
  R0 R[0] register stuck-at, every field that is a register in that mode (value 0 / 1):
       CR z, f;  HR z;  CV, LV, HV x, y;  LR x, y, z.  Constant fields (CR/HR x0, y0; z0 = 0 of the vectoring
       modes; f = 0 outside CR) are not registers and are listed as n/a.
     Expected outcome (P0 reply item 3, written by the analysis session for the design): R[0] cannot be
     bypassed, so the fault is either not repaired with an alarm, or a healthy stage is wrongly removed.
     Expected outcome of THIS model (v2 taps; written here before the final run, after the review of the first
     run): the R[0] reference signature sq_r0 = sig57(R[0]) is taken from the same faulty register that feeds
     stages 0..3, so every comparison is consistent and the fault is not detected: silent WRONG whenever the
     stuck value differs from the true bit.  The difference to the design expectation is listed as an exception.
  C  (P1 supplement, analysis-session reply to P1 question 3; not run unless named in --classes) the rows with
     in_class = yes of candidates/<mode>_candidates.tsv (screen_candidates.py: constant at the stage's normal
     iteration index over the mode's vector set, changing in the fault-free run when the stage computes a
     shifted index, normal index occurring in that run),
     each stuck at its normal-index value c, in two forms with the A and Q mechanics: CA (adder output) and
     CQ (register output).  Stuck at the other value is not in this class (it differs at the normal index too,
     like the A/Q bit-12 cases).  A candidate at bit 12 repeats an A/Q case; it is kept (the class is listed
     separately and does not change the A/Q rows or counts).
     Expected outcome (written before the run): the stuck value differs from the true bit only while the stage
     computes a shifted index, i.e. while the roving position is below it; with the v2 taps the register value
     is then compared and the stage is found: repaired (stage j removed).  clean only if the faulty value
     never reaches a compared signature.
Run: dwell 4, r_max 2, stop_at_rmax 0, flush/drain 16, sweeps 1, ndec 2 (as the v2 self-tests); A/Q/R0 cases run
CYCLES cycles.  Input stream: CR phase c, c <- (c + 17) mod 4096 (as v2); other modes vectors/<mode>_vectors.txt
in index order with stride 17 (index <- (index + 17) mod N).
Record per case: final mask, removed stages, roving, alarm, alarm_why, n_act, tail = last min(4096, outputs)
outputs compared with REF[n_act] (bad = differing outputs), outcome:
  clean      mask 0, no alarm, bad 0 (fault never changed a value or had no effect)
  repaired   no alarm, bad 0, mask != 0, every removed stage is the faulty stage (A/Q) or one of the stages the
             self-test names (S: compared with the v2 expected mask)
  removed_other  no alarm, bad 0, mask != 0, a removed stage is not the faulty one
  alarm      alarm raised (alarm_why recorded); bad counted after the alarm too
  WRONG      no alarm and bad > 0 (silent wrong output)
Usage: python -I -B inject_table.py --mode CR [--classes S,A,Q,R0[,C]] [--cycles 24000] [--bit 12] [--limit N]
       [--taps v2|v4pre] [--stream stride17|random --seed S] [--only "name1;name2"] [--cand dir]
       [--out file.tsv]
Last line: INJECT_TABLE <mode> DONE cases <n> | per-outcome counts."""
from __future__ import annotations

import argparse
import random
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import faults_v2 as fv  # noqa: E402
import rsr_modes_ref as m  # noqa: E402

FIELDS = ("x", "y", "z")
R0_FIELDS = {"CR": ("z", "f"), "HR": ("z",), "CV": ("x", "y"), "LV": ("x", "y"), "HV": ("x", "y"),
             "LR": ("x", "y", "z")}
FIDX = {"x": 0, "y": 1, "z": 2, "f": 3}
WIDTH = {"x": m.XY_W, "y": m.XY_W, "z": m.Z_W, "f": 1}


def force_bit(v, bit, val, width):
    u = v & ((1 << width) - 1)
    u = (u | (1 << bit)) if val else (u & ~(1 << bit))
    return m.wrap(u, width) if width > 1 else u


def stream(mode):
    if mode == "CR":
        return None
    rows = (HERE / "vectors" / ("%s_vectors.txt" % mode)).read_text().splitlines()
    return [tuple(int(t, 16) for t in r.split()) for r in rows]


STREAM = {"kind": "stride17", "seed": 0, "taps": "v2"}


def run_case(mode, vecs, cycles, fault_fn=None, reg_fault=None):
    dut = m.RsrModes(mode, dwell_fixed=0, taps=STREAM["taps"])
    outs, ins = [], []
    k = 0
    N = len(vecs) if vecs else 4096
    rng = random.Random("%s/%s" % (STREAM["seed"], mode)) if STREAM["kind"] == "random" else None
    if rng is not None:
        k = rng.randrange(N)
    for _ in range(cycles):
        rdy = dut.ready(1)
        inp = (0, 0, k) if vecs is None else vecs[k]
        v, y = dut.step(1, inp, en=1, dwell=4, fault_fn=fault_fn, reg_fault=reg_fault)
        if rdy:
            ins.append(inp)
            k = rng.randrange(N) if rng is not None else (k + 17) % N
        if v:
            outs.append(y)
    n_act = dut.n_act()
    tail_n = min(4096, len(outs))
    lo = len(outs) - tail_n
    bad = sum(1 for inp, val in zip(ins[lo:len(outs)], outs[lo:]) if val != m.ref_point(mode, inp, n_act))
    return dict(mask=dut.mask, roving=dut.roving, alarm=dut.alarm, why=dut.alarm_why, n_act=n_act, bad=bad)


def outcome(r, faulty):
    if r["alarm"]:
        return "alarm"
    if r["bad"]:
        return "WRONG"
    if r["mask"] == 0:
        return "clean"
    removed = [j for j in range(m.NST) if (r["mask"] >> j) & 1]
    if faulty is not None and all(j in faulty for j in removed):
        return "repaired"
    return "removed_other"


def stage_case(cls, j, fld, bit, val):
    fi, w = FIDX[fld], WIDTH[fld]
    if cls == "A":
        def fn(ctx):
            def post_rot(R_next):
                t = list(R_next[j + 1])
                t[fi] = force_bit(t[fi], bit, val, w)
                R_next[j + 1] = tuple(t)
            ctx["post_rot"] = post_rot
        return fn, None

    def rf(R):
        t = list(R[j + 1])
        t[fi] = force_bit(t[fi], bit, val, w)
        R[j + 1] = tuple(t)
        return R
    return None, rf


def r0_case(fld, bit, val):
    fi, w = FIDX[fld], WIDTH[fld]

    def rf(R):
        t = list(R[0])
        t[fi] = force_bit(t[fi], bit if w > 1 else 0, val, w)
        R[0] = tuple(t)
        return R
    return rf


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mode", required=True, choices=m.MODE_ORDER)
    ap.add_argument("--classes", default="S,A,Q,R0")
    ap.add_argument("--cycles", type=int, default=24000)
    ap.add_argument("--bit", type=int, default=12)
    ap.add_argument("--limit", type=int, default=0, help="stop after this many cases (timing runs)")
    ap.add_argument("--out", default="")
    ap.add_argument("--stream", default="stride17", choices=("stride17", "random"),
                    help="input order: stride 17 (default, as v2) or seeded random index (diagnosis runs)")
    ap.add_argument("--seed", type=int, default=20261205)
    ap.add_argument("--taps", default="v2", choices=("v2", "v4pre"), help="signature taps (v4pre: diagnosis only)")
    ap.add_argument("--only", default="", help="semicolon-separated exact case names to run (diagnosis runs)")
    ap.add_argument("--cand", default=str(HERE / "candidates"), help="directory of <mode>_candidates.tsv (class C)")
    a = ap.parse_args()
    mode = a.mode
    vecs = stream(mode)
    cls = a.classes.split(",")
    cases = []
    if "S" in cls:
        for name, mk, cyc, em, ea in fv.CASES:
            exp = "v2: mask %04x alarm %d" % (em, ea)
            faulty = [j for j in range(m.NST) if (em >> j) & 1] if em else None
            cases.append(("S", name, cyc, lambda mk=mk: (mk(), None), faulty, exp))
    for c in ("A", "Q"):
        if c in cls:
            for j in range(m.NST):
                for fld in FIELDS:
                    for val in (0, 1):
                        name = "%s st%d %s[%d]=%d" % (c, j, fld, a.bit, val)
                        cases.append((c, name, a.cycles,
                                      lambda c=c, j=j, fld=fld, val=val: stage_case(c, j, fld, a.bit, val),
                                      [j], "repaired (stage %d removed) or clean" % j))
    if "R0" in cls:
        for fld in ("x", "y", "z", "f"):
            if fld not in R0_FIELDS[mode]:
                cases.append(("R0", "R0 %s n/a (constant, not a register)" % fld, 0, None, None, "n/a"))
                continue
            for val in (0, 1):
                bit = a.bit if fld != "f" else 0
                name = "R0 %s[%d]=%d" % (fld, bit, val)
                cases.append(("R0", name, a.cycles, lambda fld=fld, val=val, bit=bit: (None, r0_case(fld, bit, val)),
                              None, "design: alarm or healthy stage removed; model (v2 taps): not detected"))
    if "C" in cls:
        rows = (Path(a.cand) / ("%s_candidates.tsv" % mode)).read_text(encoding="utf-8").splitlines()
        hdr_c = rows[0].split("\t") if rows else []
        if hdr_c[:5] != ["mode", "stage", "field", "bit", "c"] or hdr_c[-1] != "in_class":
            sys.exit("bad candidate file header")
        cand = []
        for r in rows[1:]:
            f = r.split("\t")
            if f[0] != mode:
                sys.exit("candidate file mode %s != %s" % (f[0], mode))
            if f[-1] not in ("yes", "no"):
                sys.exit("bad in_class value %r" % f[-1])
            if f[-1] == "yes":
                cand.append((int(f[1]), f[2], int(f[3]), int(f[4])))
        for form, mech in (("CA", "A"), ("CQ", "Q")):
            for j, fld, bit, val in cand:
                name = "%s st%d %s[%d]=%d" % (form, j, fld, bit, val)
                cases.append((form, name, a.cycles,
                              lambda mech=mech, j=j, fld=fld, bit=bit, val=val: stage_case(mech, j, fld, bit, val),
                              [j], "repaired (stage %d removed) or clean" % j))
    if a.only:
        keep = [k for k in a.only.split(";") if k]
        names = {c[1] for c in cases}
        missing = [k for k in keep if k not in names]
        if missing:
            sys.exit("no such case: %s" % "; ".join(missing))
        cases = [c for c in cases if c[1] in keep]
    if a.limit:
        cases = cases[:a.limit]
    STREAM["kind"], STREAM["seed"], STREAM["taps"] = a.stream, a.seed, a.taps
    print("# stream %s seed %d taps %s" % (a.stream, a.seed, a.taps))
    hdr = "mode\tclass\tcase\tcycles\texpected\tmask\tremoved\troving\talarm\talarm_why\tn_act\ttail_bad\toutcome\tsec"
    lines = [hdr]
    print(hdr)
    counts = {}
    t_all = time.time()
    for c, name, cyc, mk, faulty, exp in cases:
        if mk is None:
            row = [mode, c, name, "0", exp, "", "", "", "", "", "", "", "n/a", "0"]
        else:
            fn, rf = mk()
            t0 = time.time()
            r = run_case(mode, vecs, cyc, fault_fn=fn, reg_fault=rf)
            oc = outcome(r, faulty)
            removed = ",".join(str(j) for j in range(m.NST) if (r["mask"] >> j) & 1) or "-"
            row = [mode, c, name, str(cyc), exp, "%04x" % r["mask"], removed, str(r["roving"]), str(r["alarm"]),
                   str(r["why"]), str(r["n_act"]), str(r["bad"]), oc, "%.1f" % (time.time() - t0)]
        counts[row[12]] = counts.get(row[12], 0) + 1
        lines.append("\t".join(row))
        print(lines[-1], flush=True)
    if a.out:
        Path(a.out).write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")
    print("INJECT_TABLE %s DONE cases %d | %s | %.0f s" % (
        mode, len(cases), " ".join("%s %d" % kv for kv in sorted(counts.items())), time.time() - t_all))


if __name__ == "__main__":
    main()

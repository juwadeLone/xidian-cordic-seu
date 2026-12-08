#!/usr/bin/env python3
# P5 (TMRTRIM card) table builder: parse util_impl_hier.rpt + timing_summary.rpt
# + synth log MODE/TRIM binding for each of the 12 OOC builds -> p5_table.tsv,
# p5_compare.tsv and _parsed.json.
# Usage: python3 -I -B mk_p5_table.py <workdir> <outdir> <p3_table.tsv> <p4_table.tsv>
# Only parses report files; never hand-copies numbers.
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from mk_p4_table import (parse_hier, parse_timing, parse_mode_bound, MODES,
                         p3_lookup)

BUILDS5 = [f"TT-{m}" for m in MODES] + [f"TZ-{m}" for m in MODES]
TRIM_RE = "Parameter TRIM bound to:"


def parse_trim_bound(logpath):
    if not os.path.exists(logpath):
        return "—", 0
    n = 0
    val = "—"
    with open(logpath, errors="replace") as f:
        for line in f:
            if TRIM_RE in line:
                n += 1
                try:
                    val = line.split("bound to:")[1].strip().split()[0]
                except IndexError:
                    pass
    return val, n


def p4_tf_lookup(p4path):
    """TF (untrimmed TMR) kernel LUT/FF per mode from the P4 results table."""
    out = {}
    if not os.path.exists(p4path):
        return out
    with open(p4path, errors="replace") as f:
        hdr = f.readline().rstrip("\n").split("\t")
        idx = {c: i for i, c in enumerate(hdr)}
        for line in f:
            c = line.rstrip("\n").split("\t")
            bid = c[idx["id"]]
            if bid[:2] == "T-":
                out[bid] = (int(c[idx["total_luts"]]), int(c[idx["ffs"]]))
    return out


def main():
    work, outdir, p3path, p4path = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
    os.makedirs(outdir, exist_ok=True)
    table = []
    detail = {}
    for bid in BUILDS5:
        d = os.path.join(work, bid)
        hier = os.path.join(d, "util_impl_hier.rpt")
        tim = os.path.join(d, "timing_summary.rpt")
        log = os.path.join(d, "ooc.log")
        if not (os.path.exists(hier) and os.path.exists(tim)):
            print(f"SKIP {bid}: missing reports", file=sys.stderr)
            continue
        rows, top = parse_hier(hier)
        wns, whs, met = parse_timing(tim)
        mbound, mraw, nbind = parse_mode_bound(log)
        trimb, ntrimb = parse_trim_bound(log)
        kernel = next((r for r in rows if r["inst"] == "u_dut"
                       and "tmr_modes" in r["mod"]), None)
        krow = kernel if kernel else {
            "inst": "udut", "mod": "?", "total_luts": -1, "logic_luts": -1,
            "lutrams": -1, "srls": -1, "ffs": -1, "ramb36": -1,
            "ramb18": -1, "dsp48": -1}
        t_luts = top["total_luts"] if top else -1
        t_ffs = top["ffs"] if top else -1
        met_s = "yes" if (met and (wns is None or wns >= 0) and (whs is None or whs >= 0)) else "no"
        mode = bid[3:]
        table.append([mbound, bid, mode, krow["mod"], krow["total_luts"],
                      krow["logic_luts"], krow["lutrams"], krow["srls"], krow["ffs"],
                      krow["ramb36"], krow["ramb18"], krow["dsp48"],
                      f"{wns:.3f}" if wns is not None else "?",
                      f"{whs:.3f}" if whs is not None else "?", met_s,
                      t_luts, t_ffs, mraw, nbind, trimb, ntrimb])
        detail[bid] = {"rows": rows, "kernel": kernel, "top": top,
                       "wns": wns, "whs": whs, "met": met}

    hdr = ["mode_bound", "id", "mode", "kernel_module",
           "total_luts", "logic_luts", "lutrams", "srls", "ffs",
           "ramb36", "ramb18", "dsp48", "wns", "whs", "timing_met",
           "top_total_luts", "top_ffs", "mode_bound_log", "mode_bind_count",
           "trim_bound_log", "trim_bind_count"]
    with open(os.path.join(outdir, "p5_table.tsv"), "w") as f:
        f.write("\t".join(hdr) + "\n")
        for r in table:
            f.write("\t".join(str(x) for x in r) + "\n")

    # p5_compare.tsv: per mode TT/TF/R/U LUT+FF, TT-U, R-U, R/TT (LUT & FF each).
    # TF from p4_table.tsv (T-<mode>), R/U from p3_table.tsv.  Final row lists
    # Tc2 3802/1948 only (no ratios).
    ru = p3_lookup(p3path)
    tfu = p4_tf_lookup(p4path)
    tl = {b: next((r[4] for r in table if r[1] == b), None) for b in BUILDS5}
    tf = {b: next((r[8] for r in table if r[1] == b), None) for b in BUILDS5}
    with open(os.path.join(outdir, "p5_compare.tsv"), "w") as f:
        f.write("mode\ttt_luts\ttt_ffs\ttf_luts\ttf_ffs\tr_luts\tr_ffs\tu_luts\tu_ffs"
                "\ttt_minus_u_luts\ttt_minus_u_ffs\tr_minus_u_luts\tr_minus_u_ffs"
                "\tr_over_tt_luts\tr_over_tt_ffs\n")
        for m in MODES:
            tt_l, tt_f = tl.get(f"TT-{m}"), tf.get(f"TT-{m}")
            tf_l, tf_f = tfu.get(f"T-{m}", (None, None))
            r_l, r_f = ru.get(f"R-{m}", (None, None))
            u_l, u_f = ru.get(f"U-{m}", (None, None))
            def sub(a, b): return a - b if (a is not None and b is not None) else "?"
            def rat(a, b): return f"{a/b:.4f}" if (a is not None and b) else "?"
            f.write("\t".join(str(x) for x in [
                m, tt_l, tt_f, tf_l, tf_f, r_l, r_f, u_l, u_f,
                sub(tt_l, u_l), sub(tt_f, u_f), sub(r_l, u_l), sub(r_f, u_f),
                rat(r_l, tt_l), rat(r_f, tt_f)]) + "\n")
        f.write("\t".join(["Tc2", "3802", "1948"] + ["—"] * 12) + "\n")

    slim = {}
    for bid, dd in detail.items():
        slim[bid] = {
            "kernel": dd["kernel"], "top": dd["top"],
            "rows": dd["rows"],
            "wns": dd["wns"], "whs": dd["whs"], "met": dd["met"],
        }
    import json
    with open(os.path.join(outdir, "_parsed.json"), "w") as f:
        json.dump(slim, f)
    print(f"wrote p5_table.tsv ({len(table)} rows), p5_compare.tsv, _parsed.json")


if __name__ == "__main__":
    main()

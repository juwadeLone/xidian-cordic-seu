#!/usr/bin/env python3
# P4 (TMR card) table builder: parse util_impl_hier.rpt + timing_summary.rpt +
# synth log MODE binding for each of the 9 OOC builds -> p4_table.tsv,
# p4_compare.tsv and _parsed.json.
# Usage: python3 -I -B mk_p4_table.py <workdir> <outdir> <p3_table.tsv>
# Only parses report files; never hand-copies numbers.
import os
import re
import sys

KERNEL_RE = re.compile(r"^cordic_(rsr_modes|unprot_modes|sin_rsr_v4p_v4|tmr_modes|sin_tmr12_tc2?|tmr12_tri)(__|$)")
NUM_RE = re.compile(r"^-?\d+$")
MODE_BOUND_RE = re.compile(r"Parameter\s+MODE\s+bound\s+to:\s*(\S+)")

# [15:0] MODE packing: two-char name as 16-bit vector, first char = high byte.
MODE_HEX = {"CR": 0x4352, "CV": 0x4356, "LR": 0x4C52, "LV": 0x4C56,
            "HR": 0x4852, "HV": 0x4856}
HEX_TO_MODE = {v: k for k, v in MODE_HEX.items()}


def mode2char(raw):
    raw = raw.strip().strip('"')
    if raw in MODE_HEX:
        return raw, raw
    v = None
    m = re.match(r"^16'h([0-9a-fA-F]+)$", raw)
    if m:
        v = int(m.group(1), 16)
    elif re.match(r"^0x[0-9a-fA-F]+$", raw) or re.match(r"^\d+$", raw):
        try:
            v = int(raw, 0)
        except ValueError:
            v = None
    if v is not None and v in HEX_TO_MODE:
        return HEX_TO_MODE[v], raw
    return "?", raw


MODES = ["CR", "CV", "LR", "LV", "HR", "HV"]
BUILDS = ["A0", "TC", "TC2"] + [f"T-{m}" for m in MODES]
# per build: (kind, mode, kernel module substring, row selector)
#   rowsel "udut"  -> instance u_dut (wrapped kernels: A0, T-*)
#   rowsel "top"   -> the (top) row itself (unwrapped kernels: TC, TC2)
KIND = {"A0": ("v4-anchor", "—", "sin_rsr_v4p_v4", "udut")}
for m in MODES:
    KIND[f"T-{m}"] = ("tmr", m, "tmr_modes", "udut")
KIND["TC"] = ("tc", "—", "sin_tmr12_tc", "top")
KIND["TC2"] = ("tc2", "—", "sin_tmr12_tc2", "top")


def parse_hier(path):
    """Return (rows, top_row). rows = list of dicts."""
    rows = []
    with open(path, errors="replace") as f:
        for line in f:
            if "|" not in line:
                continue
            parts = [p.strip() for p in line.strip().strip("|").split("|")]
            if len(parts) < 4:
                continue
            inst, mod = parts[0], parts[1]
            vals = parts[2:]
            if not all(NUM_RE.match(v) for v in vals):
                continue
            row = {
                "inst": inst, "mod": mod,
                "total_luts": int(vals[0]), "logic_luts": int(vals[1]),
                "lutrams": int(vals[2]), "srls": int(vals[3]), "ffs": int(vals[4]),
                "ramb36": int(vals[5]), "ramb18": int(vals[6]), "dsp48": int(vals[7]),
            }
            rows.append(row)
    top = None
    for r in rows:
        if r["mod"] == "(top)":
            top = r
    return rows, top


def parse_timing(path):
    wns = whs = None
    met = False
    in_summary = False
    with open(path, errors="replace") as f:
        for line in f:
            if "Design Timing Summary" in line:
                in_summary = True
            if in_summary and wns is None:
                parts = line.split()
                if len(parts) >= 12 and all(re.match(r"^-?\d+\.?\d*$", p) for p in parts[:5]):
                    try:
                        wns = float(parts[0]); whs = float(parts[4])
                    except ValueError:
                        pass
            if "All user specified timing constraints are met" in line:
                met = True
    return wns, whs, met


def parse_mode_bound(logpath):
    """Return (two_char_mode, raw_log_lines_joined, n_bindings)."""
    if not os.path.exists(logpath):
        return "—", "—", 0
    raws, lines = [], []
    with open(logpath, errors="replace") as f:
        for line in f:
            m = MODE_BOUND_RE.search(line)
            if m:
                raws.append(m.group(1).strip('"'))
                lines.append(line.strip())
    if not raws:
        return "—", "—", 0
    two, _ = mode2char(raws[0])
    return two, " || ".join(dict.fromkeys(lines)), len(raws)


def pick_kernel(rows, top, kind, kmod, rowsel):
    if rowsel == "top":
        return top
    for r in rows:
        if r["inst"] == "u_dut" and kmod in r["mod"]:
            return r
    return None


def p3_lookup(p3path):
    """R/U kernel LUT/FF per mode from the P3 results table (id column)."""
    out = {}
    if not os.path.exists(p3path):
        return out
    with open(p3path, errors="replace") as f:
        hdr = f.readline().rstrip("\n").split("\t")
        idx = {c: i for i, c in enumerate(hdr)}
        for line in f:
            c = line.rstrip("\n").split("\t")
            bid = c[idx["id"]]
            if bid[:2] in ("R-", "U-"):
                out[bid] = (int(c[idx["total_luts"]]), int(c[idx["ffs"]]))
    return out


def main():
    work, outdir, p3path = sys.argv[1], sys.argv[2], sys.argv[3]
    os.makedirs(outdir, exist_ok=True)
    table = []
    detail = {}
    for bid in BUILDS:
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
        kind, mode, kmod, rowsel = KIND[bid]
        kernel = pick_kernel(rows, top, kind, kmod, rowsel)
        krow = kernel if kernel else {
            "inst": rowsel, "mod": "?", "total_luts": -1, "logic_luts": -1,
            "lutrams": -1, "srls": -1, "ffs": -1, "ramb36": -1,
            "ramb18": -1, "dsp48": -1}
        t_luts = top["total_luts"] if top else -1
        t_ffs = top["ffs"] if top else -1
        met_s = "yes" if (met and (wns is None or wns >= 0) and (whs is None or whs >= 0)) else "no"
        table.append([mbound, bid, mode, krow["mod"], krow["total_luts"],
                      krow["logic_luts"], krow["lutrams"], krow["srls"], krow["ffs"],
                      krow["ramb36"], krow["ramb18"], krow["dsp48"],
                      f"{wns:.3f}" if wns is not None else "?",
                      f"{whs:.3f}" if whs is not None else "?", met_s,
                      t_luts, t_ffs, mraw, nbind])
        detail[bid] = {"rows": rows, "kernel": kernel, "top": top,
                       "wns": wns, "whs": whs, "met": met}

    hdr = ["mode_bound", "id", "mode", "kernel_module",
           "total_luts", "logic_luts", "lutrams", "srls", "ffs",
           "ramb36", "ramb18", "dsp48", "wns", "whs", "timing_met",
           "top_total_luts", "top_ffs", "mode_bound_log", "mode_bind_count"]
    with open(os.path.join(outdir, "p4_table.tsv"), "w") as f:
        f.write("\t".join(hdr) + "\n")
        for r in table:
            f.write("\t".join(str(x) for x in r) + "\n")

    # p4_compare.tsv: per mode, T/R/U LUT+FF and T-U, R-U, R/T (LUT & FF each)
    ru = p3_lookup(p3path)
    tl = {b: next((r[4] for r in table if r[1] == b), None) for b in BUILDS}
    tf = {b: next((r[8] for r in table if r[1] == b), None) for b in BUILDS}
    with open(os.path.join(outdir, "p4_compare.tsv"), "w") as f:
        f.write("mode\tt_luts\tt_ffs\tr_luts\tr_ffs\tu_luts\tu_ffs"
                "\tt_minus_u_luts\tt_minus_u_ffs\tr_minus_u_luts\tr_minus_u_ffs"
                "\tr_over_t_luts\tr_over_t_ffs\n")
        for m in MODES:
            t_l, t_f = tl.get(f"T-{m}"), tf.get(f"T-{m}")
            r_l, r_f = ru.get(f"R-{m}", (None, None))
            u_l, u_f = ru.get(f"U-{m}", (None, None))
            def sub(a, b): return a - b if (a is not None and b is not None) else "?"
            def rat(a, b): return f"{a/b:.4f}" if (a is not None and b) else "?"
            f.write("\t".join(str(x) for x in [
                m, t_l, t_f, r_l, r_f, u_l, u_f,
                sub(t_l, u_l), sub(t_f, u_f), sub(r_l, u_l), sub(r_f, u_f),
                rat(r_l, t_l), rat(r_f, t_f)]) + "\n")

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
    print(f"wrote p4_table.tsv ({len(table)} rows), p4_compare.tsv, _parsed.json")


if __name__ == "__main__":
    main()

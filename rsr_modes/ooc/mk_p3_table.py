#!/usr/bin/env python3
# P3 table builder: parse util_impl_hier.rpt + timing_summary.rpt + synth log MODE
# binding for each of the 13 OOC builds -> p3_table.tsv and p3_delta.tsv.
# Usage: python3 -I -B mk_p3_table.py <workdir> <outdir>
# Only parses report files; never hand-copies numbers.
import os
import re
import sys

KERNEL_RE = re.compile(r"^cordic_(rsr_modes|unprot_modes|sin_rsr_v4p_v4)(__|$)")
NUM_RE = re.compile(r"^-?\d+$")
MODE_BOUND_RE = re.compile(r"Parameter\s+MODE\s+bound\s+to:\s*(\S+)")
MODE_BOUND_LINE_RE = re.compile(r"^.*Parameter\s+MODE\s+bound\s+to:.*$")

# [15:0] MODE packing: two-char name as 16-bit vector, first char = high byte.
MODE_HEX = {"CR": 0x4352, "CV": 0x4356, "LR": 0x4C52, "LV": 0x4C56,
            "HR": 0x4852, "HV": 0x4856}
HEX_TO_MODE = {v: k for k, v in MODE_HEX.items()}


def mode2char(raw):
    """Convert a synth-log 'Parameter MODE bound to:' token to the 2-char mode.
    Accepts 'CR', '\"CR\"', 16'h4352, 4352, 0x4352; returns (two_char, raw)."""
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

BUILDS = ["A0"] + [f"{k}-{m}" for k in ("R", "U") for m in ("CR", "CV", "LR", "LV", "HR", "HV")]
KIND = {"A0": ("v4-anchor", "—")}
for m in ("CR", "CV", "LR", "LV", "HR", "HV"):
    KIND[f"R-{m}"] = ("rsr", m)
    KIND[f"U-{m}"] = ("unprot", m)


def parse_hier(path):
    """Return (rows, kernel_row, top_row). rows = list of dicts."""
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
    kernel = None
    top = None
    for r in rows:
        if r["inst"] == "u_dut" and KERNEL_RE.match(r["mod"]):
            kernel = r
        if r["mod"] == "(top)":
            top = r
    return rows, kernel, top


def parse_timing(path):
    """Return (wns, whs, met_phrase)."""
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
    """Return (two_char_mode, raw_log_lines_joined)."""
    if not os.path.exists(logpath):
        return "—", "—"
    raws, lines = [], []
    with open(logpath, errors="replace") as f:
        for line in f:
            m = MODE_BOUND_RE.search(line)
            if m:
                raws.append(m.group(1).strip('"'))
                lines.append(line.strip())
    seen = []
    for v in raws:
        if v not in seen:
            seen.append(v)
    if not seen:
        return "—", "—"
    two, _ = mode2char(seen[0])
    return two, " || ".join(dict.fromkeys(lines))


def main():
    work, outdir = sys.argv[1], sys.argv[2]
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
        rows, kernel, top = parse_hier(hier)
        wns, whs, met = parse_timing(tim)
        mbound, mraw = parse_mode_bound(log)
        kind, mode = KIND[bid]
        if kernel is None:
            print(f"WARN {bid}: no kernel row", file=sys.stderr)
            krow = {"inst": "u_dut", "mod": "?", "total_luts": -1, "logic_luts": -1,
                    "lutrams": -1, "srls": -1, "ffs": -1, "ramb36": -1,
                    "ramb18": -1, "dsp48": -1}
        else:
            krow = kernel
        t_luts = top["total_luts"] if top else -1
        t_ffs = top["ffs"] if top else -1
        met_s = "yes" if (met and (wns is None or wns >= 0) and (whs is None or whs >= 0)) else "no"
        table.append([mbound, bid, mode, krow["mod"], krow["total_luts"],
                      krow["logic_luts"], krow["lutrams"], krow["srls"], krow["ffs"],
                      krow["ramb36"], krow["ramb18"], krow["dsp48"],
                      f"{wns:.3f}" if wns is not None else "?",
                      f"{whs:.3f}" if whs is not None else "?", met_s,
                      t_luts, t_ffs, mraw])
        detail[bid] = {"rows": rows, "kernel": kernel, "top": top,
                       "wns": wns, "whs": whs, "met": met}

    # card section 5 column order: bound MODE, id, mode, kernel, Total LUTs,
    # Logic LUTs, LUTRAMs, SRLs, FFs, RAMB36, RAMB18, DSP48, WNS, WHS,
    # timing_met; trailing extras: top_total_luts, top_ffs, mode_bound_raw_log
    hdr = ["mode_bound", "id", "mode", "kernel_module",
           "total_luts", "logic_luts", "lutrams", "srls", "ffs",
           "ramb36", "ramb18", "dsp48", "wns", "whs", "timing_met",
           "top_total_luts", "top_ffs", "mode_bound_log"]
    with open(os.path.join(outdir, "p3_table.tsv"), "w") as f:
        f.write("\t".join(hdr) + "\n")
        for r in table:
            f.write("\t".join(str(x) for x in r) + "\n")

    # p3_delta.tsv: per mode, RSR minus unprotected (kernel Total LUTs / FFs)
    # column indices in table rows: 4=total_luts, 8=ffs
    lut = {b: next((r[4] for r in table if r[1] == b), None) for b in BUILDS}
    ff = {b: next((r[8] for r in table if r[1] == b), None) for b in BUILDS}
    with open(os.path.join(outdir, "p3_delta.tsv"), "w") as f:
        f.write("mode\trsr_total_luts\tunprot_total_luts\td_luts\trsr_ffs\tunprot_ffs\td_ffs\n")
        for m in ("CR", "CV", "LR", "LV", "HR", "HV"):
            rl, ul = lut.get(f"R-{m}"), lut.get(f"U-{m}")
            rf, uf = ff.get(f"R-{m}"), ff.get(f"U-{m}")
            dl = rl - ul if (rl is not None and ul is not None) else "?"
            df = rf - uf if (rf is not None and uf is not None) else "?"
            f.write(f"{m}\t{rl}\t{ul}\t{dl}\t{rf}\t{uf}\t{df}\n")

    # stash parsed detail for g_checks.py reuse
    import json
    slim = {}
    for bid, dd in detail.items():
        slim[bid] = {
            "kernel": dd["kernel"], "top": dd["top"],
            "rows": [{k: v for k, v in r.items()} for r in dd["rows"]],
            "wns": dd["wns"], "whs": dd["whs"], "met": dd["met"],
        }
    with open(os.path.join(outdir, "_parsed.json"), "w") as f:
        json.dump(slim, f)
    print(f"wrote p3_table.tsv ({len(table)} rows), p3_delta.tsv, _parsed.json")


if __name__ == "__main__":
    main()

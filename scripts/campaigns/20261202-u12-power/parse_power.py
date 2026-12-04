# -*- coding: utf-8 -*-
"""Task 20261202-u12-power: parse_power.py of task 20261201-lab-power-v4tc2 with the kinds taken from PW_KINDS
(default "unp tc2 rsr", the original); this task sets PW_KINDS=unp12, so the ratio lines print "-" and the ratios
to TMR / RSR are formed from the run2 results by the analysis session.
Original: Task 20261201-lab-power-v4tc2: read the report_power text reports and the bench logs of a results directory and
write report/power_summary.tsv, report/tb_summary.tsv and report/summary.txt.  Standard library only; it reads
files and computes, it never changes a report.  Numbers are converted to mW; '<0.001'-style cells are read as 0
and flagged.

  python parse_power.py <results dir>

Layout read (written by run_power.sh):
  A/<kind>/power_full.rpt, A/<kind>/power_zero.rpt
  B/<kind>/S<n>/power_full.rpt, B/<kind>/S<n>/power_zero.rpt, B/<kind>/vivado_B.console.txt (PWR B<n> lines)
  sim/<kind>_S<n>.xsim.txt (PWRTB lines)
Per case: dut_full = u_dut row of power_full; dut_zero = u_dut row of power_zero (clock-related remainder);
d_<row> = chip On-Chip row of power_full minus that of power_zero (u_dut's activity-dependent share of the row).
Ratios rsr/tc2, rsr/unp, tc2/unp on dut_full.  For S1 vs S2: rel = max(r1/r2, r2/r1) - 1 of the rsr/tc2 ratio
(scheme section 4, item 2, threshold 10 %; judged by the analysis session, printed here only).
Record only: power per accepted sample in the window, dut_full * win / launched_win (RSR accepts no input while
o_ready is low).
"""
import os
import re
import sys

KINDS = tuple(os.environ.get("PW_KINDS", "unp tc2 rsr").split())
ROWS = ("Clocks", "Slice Logic", "Signals")


def num(cell):
    c = cell.strip()
    if c.startswith("<"):
        return 0.0, True
    try:
        return float(c), False
    except ValueError:
        return None, False


def to_mw(v, unit):
    if v is None:
        return None
    return v * {"W": 1000.0, "mW": 1.0, "uW": 0.001}[unit]


def parse_rpt(path):
    """dict: dynamic, rows{Clocks, Slice Logic, Signals}, dut, matched, confidence, saif, unit; all power in mW."""
    out = {"path": path, "flags": []}
    if not os.path.isfile(path):
        out["missing"] = True
        return out
    txt = open(path, encoding="utf-8", errors="replace").read().splitlines()
    sec = None
    unit_onchip = unit_hier = None
    for ln in txt:
        s = ln.strip()
        m = re.match(r"^\|\s*Dynamic \((\w+)\)\s*\|\s*([^|]+)\|", s)
        if m:
            v, f = num(m.group(2))
            out["dynamic"] = to_mw(v, m.group(1))
            if f:
                out["flags"].append("dynamic<")
        m = re.match(r"^\|\s*Design Nets Matched\s*\|\s*([^|]+)\|", s)
        if m:
            out["matched"] = m.group(1).strip()
        m = re.match(r"^\|\s*Confidence Level\s*\|\s*([^|]+)\|", s)
        if m:
            out["confidence"] = m.group(1).strip()
        m = re.match(r"^\|\s*Simulation Activity File\s*\|\s*([^|]+)\|", s)
        if m:
            out["saif"] = m.group(1).strip()
        m = re.match(r"^\|\s*On-Chip\s*\|\s*Power \((\w+)\)", s)
        if m:
            sec, unit_onchip = "onchip", m.group(1)
            continue
        m = re.match(r"^\|\s*Name\s*\|\s*Power \((\w+)\)", s)
        if m:
            sec, unit_hier = "hier", m.group(1)
            continue
        if sec == "onchip":
            m = re.match(r"^\|\s*([A-Za-z /]+?)\s*\|\s*([^|]+)\|", s)
            if m and m.group(1) in ROWS:
                v, f = num(m.group(2))
                out.setdefault("rows", {})[m.group(1)] = to_mw(v, unit_onchip)
                if f:
                    out["flags"].append(m.group(1) + "<")
            if m and m.group(1) == "Total":
                sec = None
        if sec == "hier":
            m = re.match(r"^\|\s*u_dut\s*\|\s*([^|]+)\|", s)
            if m and "dut" not in out:
                v, f = num(m.group(1))
                out["dut"] = to_mw(v, unit_hier)
                if f:
                    out["flags"].append("u_dut<")
    out["unit"] = "%s/%s" % (unit_onchip, unit_hier)
    return out


def parse_tb(path):
    d = {}
    if not os.path.isfile(path):
        return d
    for ln in open(path, encoding="utf-8", errors="replace"):
        if not ln.startswith("PWRTB "):
            continue
        t = ln.split()
        if t[1] in ("counts", "rsr"):
            for i in range(2, len(t) - 1, 2):
                d[t[i]] = t[i + 1]
        elif t[1] == "RESULT":
            d["result"] = t[2]
    return d


def parse_console(path):
    """PWR B<n> dut_signal_net_segments a dut_flat_nets b -> {n: (a, b)}."""
    d = {}
    if not os.path.isfile(path):
        return d
    for ln in open(path, encoding="utf-8", errors="replace"):
        m = re.match(r"^PWR B(\d) dut_signal_net_segments (\d+) dut_flat_nets (\d+)", ln)
        if m:
            d[int(m.group(1))] = (int(m.group(2)), int(m.group(3)))
    return d


def fmt(v, nd=3):
    return "-" if v is None else ("%.*f" % (nd, v))


def main():
    res = sys.argv[1]
    rep = os.path.join(res, "report")
    os.makedirs(rep, exist_ok=True)
    cases = [("A", None)] + [("B", 1), ("B", 2)]
    rows = []
    dut = {}
    for step, n in cases:
        case = "A" if step == "A" else "S%d" % n
        for k in KINDS:
            base = os.path.join(res, "A", k) if step == "A" else os.path.join(res, "B", k, "S%d" % n)
            f = parse_rpt(os.path.join(base, "power_full.rpt"))
            z = parse_rpt(os.path.join(base, "power_zero.rpt"))
            r = {"case": case, "kind": k, "unit": f.get("unit"),
                 "dynamic_full": f.get("dynamic"), "dut_full": f.get("dut"), "dut_zero": z.get("dut"),
                 "matched": f.get("matched", "-"), "confidence": f.get("confidence", "-"),
                 "saif": f.get("saif", "-"), "flags": ",".join(f["flags"] + ["zero:" + x for x in z["flags"]]) or "-",
                 "missing": "yes" if (f.get("missing") or z.get("missing")) else "no"}
            for row in ROWS:
                a = f.get("rows", {}).get(row)
                b = z.get("rows", {}).get(row)
                r["d_" + row.replace(" ", "_")] = None if a is None or b is None else a - b
            a, b = f.get("dynamic"), z.get("dynamic")
            r["d_dynamic"] = None if a is None or b is None else a - b
            if step == "B":
                cons = parse_console(os.path.join(res, "B", k, "vivado_B.console.txt")).get(n)
                r["dut_flat_nets"] = cons[1] if cons else None
                m = re.search(r"\((\d+)\s*/\s*(\d+)\)", r["matched"]) or re.search(r"(\d+)\s+of\s+(\d+)", r["matched"])
                r["matched_n"] = int(m.group(1)) if m else None
                r["dut_match_pct"] = (100.0 * r["matched_n"] / cons[1]) if (m and cons and cons[1]) else None
                tb = parse_tb(os.path.join(res, "sim", "%s_S%d.xsim.txt" % (k, n)))
                r["tb_result"] = tb.get("result", "-")
                lw = int(tb["launched_win"]) if "launched_win" in tb else None
                r["launched_win"] = lw
            rows.append(r)
            dut[(case, k)] = r["dut_full"]

    cols = ["case", "kind", "unit", "dut_full", "dut_zero", "d_Signals", "d_Slice_Logic", "d_Clocks", "d_dynamic",
            "dynamic_full", "matched", "matched_n", "dut_flat_nets", "dut_match_pct", "confidence", "saif",
            "tb_result", "launched_win", "flags", "missing"]
    with open(os.path.join(rep, "power_summary.tsv"), "w", encoding="utf-8", newline="\n") as fh:
        fh.write("\t".join(cols) + "\n")
        for r in rows:
            fh.write("\t".join(fmt(r.get(c)) if isinstance(r.get(c), float) else str(r.get(c, "-")) for c in cols) + "\n")

    with open(os.path.join(rep, "tb_summary.tsv"), "w", encoding="utf-8", newline="\n") as fh:
        keys = None
        for k in KINDS:
            for n in (1, 2):
                tb = parse_tb(os.path.join(res, "sim", "%s_S%d.xsim.txt" % (k, n)))
                if keys is None:
                    keys = ["kind", "seq", "result", "launched_all", "outputs_all", "errors_all", "launched_win",
                            "outputs_win", "errors_win", "notready_win", "pending_end", "roving_win", "pos_seen",
                            "pos_moves_win", "end_to_end", "mask_cyc", "alarm_cyc", "nact_other", "coll_cyc", "mis_cyc"]
                    fh.write("\t".join(keys) + "\n")
                tb.update({"kind": k, "seq": str(n)})
                fh.write("\t".join(tb.get(x, "-") for x in keys) + "\n")

    lines = ["power check summary (mW; evidence layer: post-route Vivado 2018.3 report_power estimate; A = explicit",
             "pin settings, vectorless inside; S1/S2 = SAIF of the post-route functional netlist simulation)", ""]
    for r in rows:
        lines.append("%-3s %-3s u_dut %s  (signals %s, logic %s, clocks %s, clock-related remainder %s)  matched %s  "
                     "u_dut match %s%%  confidence %s  tb %s"
                     % (r["case"], r["kind"], fmt(r["dut_full"]), fmt(r["d_Signals"]), fmt(r["d_Slice_Logic"]),
                        fmt(r["d_Clocks"]), fmt(r["dut_zero"]), r["matched"], fmt(r.get("dut_match_pct"), 1),
                        r["confidence"], r.get("tb_result", "-")))
    lines.append("")
    ratio = {}
    for case in ("A", "S1", "S2"):
        u, t, s = dut.get((case, "unp")), dut.get((case, "tc2")), dut.get((case, "rsr"))
        def q(a, b):
            return None if (a is None or not b) else a / b
        ratio[case] = q(s, t)
        lines.append("%-3s rsr/tc2 %s  rsr/unp %s  tc2/unp %s" % (case, fmt(q(s, t)), fmt(q(s, u)), fmt(q(t, u))))
    r1, r2 = ratio.get("S1"), ratio.get("S2")
    rel = None if (not r1 or not r2) else max(r1 / r2, r2 / r1) - 1.0
    lines.append("S1 vs S2 rsr/tc2: rel = max(r1/r2, r2/r1) - 1 = %s (scheme 4.2 threshold 0.10; judged by the "
                 "analysis session)" % fmt(rel, 4))
    lines.append("")
    lines.append("record only: u_dut power per accepted sample, dut_full * win / launched_win (mW at one sample per clock)")
    for r in rows:
        if r["case"] != "A" and r.get("launched_win") and r["dut_full"] is not None:
            win = int(os.environ.get("PW_WIN", "28000"))
            lines.append("%-3s %-3s launched_win %d  %s" % (r["case"], r["kind"], r["launched_win"],
                                                             fmt(r["dut_full"] * win / r["launched_win"])))
    gaps = ["%s/%s" % (r["case"], r["kind"]) for r in rows
            if r["missing"] == "yes" or r["dut_full"] is None or r["dut_zero"] is None]
    lines.append("")
    lines.append("missing u_dut numbers: %s" % (" ".join(gaps) if gaps else "none"))
    open(os.path.join(rep, "summary.txt"), "w", encoding="utf-8", newline="\n").write("\n".join(lines) + "\n")
    print("\n".join(lines))
    return 1 if gaps else 0


if __name__ == "__main__":
    sys.exit(main())

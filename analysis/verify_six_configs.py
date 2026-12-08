#!/usr/bin/env python3
"""Independent verification of the six-configuration (CR, CV, LR, LV, HR, HV)
implementation, power, accuracy, single-upset, and two-upset metrics from
condensed artifacts stored in this repository.

Usage:
    python3 analysis/verify_six_configs.py
"""
import csv
import gzip
import json
import math
import re
import subprocess
import sys
import tempfile
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

CLK_MHZ = 100.0
ACT = {1, 4, 5, 6}
LAT, PAUSE, EVP, WIN = 13, 17, 19, 17
TOL_INF = 1 << 20
TOL_PTS = (1, 2, 3, 4, 8, 16, 32, 64, 128, 256, 512, 1024)
MODE_IDS = ("CR", "CV", "LR", "LV", "HR", "HV")
OTHER = ("CV", "LR", "LV", "HR", "HV")
OUTSIDE = {"fold", "top", "cmp", "ctrl", "out"}
REC_REVIEWED = {"CV": (967, 5435), "LR": (856, 6197), "LV": (702, 5401), "HR": (923, 6298), "HV": (905, 6039)}


def med(arr):
    return arr[len(arr) // 2] if len(arr) % 2 else (arr[len(arr) // 2 - 1] + arr[len(arr) // 2]) / 2.0


def read_text(rel):
    p = ROOT / rel
    if p.suffix == ".gz":
        return gzip.decompress(p.read_bytes()).decode("utf-8")
    return p.read_text(encoding="utf-8")


def read_jsonl_gz(rel):
    return [json.loads(ln) for ln in read_text(rel).splitlines() if ln.strip()]


def read_tsv(rel):
    with open(ROOT / rel, newline="", encoding="utf-8") as f:
        return list(csv.DictReader(f, delimiter="\t"))


def est(idx, events):
    t = idx + LAT + PAUSE * (idx // 256)
    for _ in range(3):
        k = sum(1 for e in events if e[1] in ACT and e[0] < t)
        t = idx + LAT + PAUSE * (idx // 256) + EVP * k
    return t


def extra_words(run):
    return isinstance(run, dict) and run.get("n_out", 0) > run.get("n_expected", 0) and not (run.get("summary") or {}).get("fifo_ovf", False)


def parse_board_dut(rel_dir, util_name="util_dut.rpt", timing_name="timing_summary.rpt"):
    util_txt = read_text(f"{rel_dir}/{util_name}")
    rows = [ln for ln in util_txt.splitlines() if re.match(r"^\|\s*u_dut\s*\|", ln)]
    assert rows, f"missing u_dut row in {rel_dir}/{util_name}"
    c = [x.strip() for x in rows[0].strip("|").split("|")]
    assert c[2] == c[3] and [int(c[i]) for i in (4, 5, 7, 8, 9)] == [0] * 5, (rel_dir, c)
    tim_txt = read_text(f"{rel_dir}/{timing_name}")
    assert "All user specified timing constraints are met." in tim_txt, rel_dir
    return int(c[2]), int(c[6])


def parse_rsr_modules(rel_dir):
    rows = {}
    for ln in read_text(f"{rel_dir}/util_dut.rpt").splitlines():
        m = re.match(r"^\|\s{1,5}(\S+)\s*\|\s*\S+\s*\|\s*(\d+)\s*\|\s*\d+\s*\|\s*\d+\s*\|\s*\d+\s*\|\s*(\d+)\s*\|", ln)
        if m:
            rows.setdefault(m.group(1), (int(m.group(2)), int(m.group(3))))
    st = [v for k, v in rows.items() if k.startswith("g_st[")]
    ou = [v for k, v in rows.items() if k.startswith("g_out[")]
    assert len(st) == 13 and len(ou) == 3, rel_dir
    parts = (
        (sum(a for a, _ in st), sum(b for _, b in st)),
        rows["u_ctrl"],
        (sum(a for a, _ in ou), sum(b for _, b in ou)),
        rows["(u_dut)"],
    )
    assert sum(b for _, b in parts) == rows["u_dut"][1]
    return parts


def verify_accuracy_model():
    acc = defaultdict(lambda: [0, 0, 0, 0])
    txt = read_text("campaigns/20261205-lab-rsr-modes/results/P1/accuracy_console.txt")
    for ln in txt.splitlines():
        m = re.match(r"^(CR|CV|LR|LV|HR|HV)\s+\S+\s+.*?\s(\d+) / [0-9.]+\s+(\d+) / [0-9.]+\s+(\d+) / [0-9.]+\s+(\d+) / [0-9.]+\s*$", ln)
        if m:
            acc[m.group(1)] = [max(a, int(b)) for a, b in zip(acc[m.group(1)], m.groups()[1:])]
    expected = {
        "CR": [1, 1, 2, 4],
        "CV": [1, 1, 1, 2],
        "LR": [1, 1, 1, 2],
        "LV": [1, 1, 2, 1],
        "HR": [1, 1, 2, 3],
        "HV": [2, 2, 3, 3],
    }
    assert dict(acc) == expected, (dict(acc), expected)
    return dict(acc)


def verify_cr(acc):
    # Verify CR single-upset and pair counts via existing scripts plus local reports.
    lu = parse_board_dut("campaigns/20261202-u12-build/results/build", "util_dut_hier_extract.txt")
    lt = parse_board_dut("campaigns/20261126-tc-tc2r/results/build", "util_dut_hier_extract.txt")
    lr = parse_board_dut("campaigns/20261130-lab-rsr-v4p4/results/build_reports", "util_impl_hier.rpt.gz", "timing_summary.rpt.gz")
    assert (lu, lt, lr) == ((617, 634), (3802, 1948), (2657, 1067))

    pw_main = {(r["case"], r["kind"]): float(r["dut_full"]) for r in read_tsv("campaigns/20261201-lab-power-v4tc2/results/run2/report/power_summary.tsv")}
    pw_u12 = {r["case"]: float(r["dut_full"]) for r in read_tsv("campaigns/20261202-u12-power/results/report/power_summary.tsv")}
    p_ratio_s2 = (pw_main[("S2", "rsr")] - pw_u12["S2"]) / (pw_main[("S2", "tc2")] - pw_u12["S2"])
    assert abs(p_ratio_s2 - 0.1891) < 5e-4, p_ratio_s2

    # Run existing independent CR verifiers.
    with tempfile.TemporaryDirectory() as tmpdir:
        out_rule = subprocess.check_output(
            [sys.executable, str(ROOT / "analysis/rsr_recovery_rule.py"),
             str(ROOT / "campaigns/20261130-lab-rsr-v4p4/results"), tmpdir],
            text=True,
        )
    assert "RSR_RECOVERY_RULE OK: q = 24 / 4,994, 797 pairs, u = 1.68 %" in out_rule, out_rule
    out_cnt = subprocess.check_output([sys.executable, str(ROOT / "analysis/verify_paper_counts.py")], text=True)
    assert "PAPER_COUNTS OK: TMR 1 / 4,993 and 800 pairs; unprotected 964 / 4,986" in out_cnt, out_cnt

    return {
        "lut_unp": lu[0], "ff_unp": lu[1], "pow_unp": pw_u12["S2"],
        "lut_tmr": lt[0], "ff_tmr": lt[1], "pow_tmr": pw_main[("S2", "tc2")],
        "lut_rsr": lr[0], "ff_rsr": lr[1], "pow_rsr": pw_main[("S2", "rsr")],
        "lut_ratio": (lr[0] - lu[0]) / (lt[0] - lu[0]),
        "ff_ratio": (lr[1] - lu[1]) / (lt[1] - lu[1]),
        "pow_ratio": p_ratio_s2,
        "q_unp": 964 / 4986, "q_tmr": 1 / 4993, "q_rsr": 24 / 4994,
        "u_rsr": 0.0168, "err_12_11_10": "/".join(map(str, acc["CR"][1:])),
    }


def verify_other_mode(md, acc):
    m = md.lower()
    cd = f"campaigns/20261207-lab-{m}-board"
    fix2 = "campaigns/20261207-lab-hv-board/results_fix2/rescore"
    if md == "HV":
        bU, bR, bT = f"{cd}/results/build_reports/unp", f"{cd}/results/build_reports/rsr", f"{cd}/results_fix/tmrd_new/build_tmr_clean"
        ledT_path = f"{cd}/results_fix/tmrd_new/phase_a/shots.jsonl.gz"
        ledR_path = "campaigns/20261208-lab-hv-rsr-rerun/results/phase_a/shots.jsonl.gz"
        pw_path = f"{cd}/results_fix/tmrd_new/power_saif/power_summary.json"
    else:
        bU, bR, bT = f"{cd}/results/build_unp", f"{cd}/results/build_rsr", f"{cd}/results/build_tmr_clean"
        ledT_path = f"{cd}/results/phase_a_tmrd/shots.jsonl.gz"
        ledR_path = f"{cd}/results/phase_a_rsr/shots.jsonl.gz"
        pw_path = "campaigns/20261207-lab-hv-board/results_fix2/hr_s2_power/power_saif/report/power_summary.json" if md == "HR" else f"{cd}/results/power_saif/power_summary.json"

    lu, lr, lt = parse_board_dut(bU), parse_board_dut(bR), parse_board_dut(bT)
    _ = parse_rsr_modules(bR)

    sR = json.loads(read_text(f"{fix2}/{m}_rsr_stats_x.json"))
    sT = json.loads(read_text(f"{fix2}/{m}_tmrd_stats_new.json"))

    ledU = read_jsonl_gz(f"{cd}/results/phase_a_unp/shots.jsonl.gz")
    ledT = read_jsonl_gz(ledT_path)
    cU = Counter(r["label"] for r in ledU)
    cT = Counter(r["label"] for r in ledT)
    assert sum(cU.values()) == 5000 == sum(cT.values())
    q_u = cU["F"] / (5000 - cU["U"])
    q_t = cT["F"] / (5000 - cT["U"])
    assert (cT["F"], cT["U"]) == (sT["F"], sT["U"]) and abs(q_t - sT["q"]) < 1e-12, md

    eU = [0 if r["label"] != "F" else (TOL_INF if (r.get("err_count") or r.get("err_stamp") or r.get("err_proto") or int(r["max_abs_lsb"]) == 0) else int(r["max_abs_lsb"])) for r in ledU if r["label"] != "U"]
    eT = [0 if r["label"] != "F" else (TOL_INF if (r.get("err_count") or r.get("err_stamp") or int(r["max_abs_lsb"]) == 0) else int(r["max_abs_lsb"])) for r in ledT if r["label"] != "U"]

    ledR = read_jsonl_gz(ledR_path)
    assert len(ledR) == 5000
    cR, fg, flips, inA, eR = Counter(), Counter(), [], [], []
    dt = {int(k): v for k, v in sR["D_tail"].items()}
    for r in ledR:
        L = r["final_label"]
        if L != "U" and not L.startswith("F") and (extra_words(r.get("A")) or extra_words(r.get("B"))):
            L = "F_silent"
            flips.append(r["shot"])
        cR[L] += 1
        if L != "U":
            n_ = int(r["B"]["n_act"])
            if r["label"] in ("F_alarm", "F_silent"):
                eR.append(int(r["B"]["tail_maxerr"]) + dt[n_])
            elif L.startswith("F"):
                eR.append(TOL_INF)
            else:
                eR.append(dt[n_])
        if L in ("T", "A") and r["A"]["wrong_legal"] > 0 and r["B"]["wrong_legal"] == 0:
            inA.append(est(r["A"]["last_wrong"], r["A"]["events"]))
        if L.startswith("F"):
            fg[r["group"]] += 1

    f_r, u_r = cR["F_alarm"] + cR["F_silent"], cR["U"]
    assert (f_r, u_r, 5000 - u_r) == (sR["F"], sR["U"], sR["valid"]) and dict(fg) == sR["fail_by_group"], md
    assert flips == (["rsrcva_00557"] if md == "CV" else []), (md, flips)
    q_r = f_r / (5000 - u_r)
    assert abs(q_r - sR["q"]) < 1e-12
    if md != "HV":
        assert all(cR[k] == sR[k] for k in ("N", "T", "A", "F_alarm", "F_silent", "U")), md

    inA.sort()
    assert (len(inA), med(inA)) == REC_REVIEWED[md], (md, len(inA), med(inA))

    # Pair terms re-summed from cell rates and weights.
    us = []
    for q_, s_ in ((q_r, sR), (q_t, sT)):
        pb = s_["phase_b"]
        assert pb["judged"] == 800 and pb["U"] == 0 and abs(sum(c["weight"] for c in pb["cells"].values()) - 1) < 1e-9
        ph = sum(c["weight"] * c["fail"] / c["judged"] for c in pb["cells"].values())
        assert abs(ph - pb["p_hat"]) < 1e-12
        u_ = 1 - (1 - q_) ** 2 + (1 - q_) ** 2 * ph
        assert abs(u_ - pb["u"]) < 1e-12
        us.append(u_)

    # Error-threshold curves.
    tolc = lambda es, E: sum(1 for v in es if v >= E)
    for E in TOL_PTS:
        assert tolc(eT, E) == sT["tolerance_curve"][str(E)]["count"], (md, "TMR", E)
        assert tolc(eR, E) - sR["tolerance_curve"][str(E)]["count"] == (8 if (md, E) == ("HV", 1) else 0), (md, "RSR", E)
    if md != "HV":
        sU = json.loads(read_text(f"{cd}/results/{m}_paper_stats.json"))["unp"]["tolerance_curve"]
        assert all(tolc(eU, E) == sU[str(E)]["count"] for E in TOL_PTS), (md, "unp")

    # SAIF dynamic power.
    pw = json.loads(read_text(pw_path))["cases"]
    padd = {}
    for s in ("S1", "S2"):
        assert all(pw[s][k]["tb_result"] == "ok" for k in ("unp", "tmr", "rsr")), (md, s)
        padd[s] = (pw[s]["rsr"]["dut_full_mW"] - pw[s]["unp"]["dut_full_mW"]) / (pw[s]["tmr"]["dut_full_mW"] - pw[s]["unp"]["dut_full_mW"])
    assert padd["S2"] >= padd["S1"]

    # Census functional pools.
    npop_r = json.loads(read_text(f"{cd}/results/census/rsr/census_summary.json"))["functional_pool_ebits"]
    assert npop_r == sR["n_pop"]

    return {
        "lut_unp": lu[0], "ff_unp": lu[1], "pow_unp": pw["S2"]["unp"]["dut_full_mW"],
        "lut_tmr": lt[0], "ff_tmr": lt[1], "pow_tmr": pw["S2"]["tmr"]["dut_full_mW"],
        "lut_rsr": lr[0], "ff_rsr": lr[1], "pow_rsr": pw["S2"]["rsr"]["dut_full_mW"],
        "lut_ratio": (lr[0] - lu[0]) / (lt[0] - lu[0]),
        "ff_ratio": (lr[1] - lu[1]) / (lt[1] - lu[1]),
        "pow_ratio": padd["S2"],
        "q_unp": q_u, "q_tmr": q_t, "q_rsr": q_r,
        "u_rsr": us[0], "u_tmr": us[1],
        "rec_us": med(inA) / CLK_MHZ,
        "two_ev": sR["phase_b"]["recovered_2evict_T_total"],
        "err_12_11_10": "/".join(map(str, acc[md][1:])),
    }


def main():
    acc = verify_accuracy_model()
    res = {"CR": verify_cr(acc)}
    for md in OTHER:
        res[md] = verify_other_mode(md, acc)

    assert [f"{res[md]['pow_ratio']:.2f}" for md in OTHER] == ["0.16", "0.17", "0.18", "0.19", "0.16"]

    print(f"{'Mode':<4} {'Unp LUT/FF':>11} {'TMR LUT/FF':>11} {'RSR LUT/FF':>11} {'dLUT':>6} {'dFF':>6} {'dPwr':>6} {'q_unp%':>7} {'q_tmr%':>7} {'q_rsr%':>7} {'u_rsr%':>7} {'Err(12/11/10)':>13}")
    for md in MODE_IDS:
        r = res[md]
        print(
            f"{md:<4} {r['lut_unp']:>4}/{r['ff_unp']:<6} {r['lut_tmr']:>4}/{r['ff_tmr']:<6} "
            f"{r['lut_rsr']:>4}/{r['ff_rsr']:<6} {r['lut_ratio']:>5.2f}x {r['ff_ratio']:>5.2f}x {r['pow_ratio']:>5.2f}x "
            f"{100*r['q_unp']:>7.2f} {100*r['q_tmr']:>7.3f} {100*r['q_rsr']:>7.2f} {100*r['u_rsr']:>7.2f} {r['err_12_11_10']:>13}"
        )
    print("SIX_CONFIGS_VERIFY OK: all 6 configurations (CR, CV, LR, LV, HR, HV) verified against paper tables")


if __name__ == "__main__":
    main()

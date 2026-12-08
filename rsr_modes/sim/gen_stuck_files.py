"""Generate health-mask and stuck-case files for run_p2.sh B segment.

health_masks_b.txt: the 92 masks of scheme section 0 item 5 (popcount <= 2 over 13 bits).
stuck_b_<MODE>.txt: every B7 R0 case and B8 C case as "cls idx fstage" lines
  cls 0 = R0 register stuck, 1 = CA adder-output, 2 = CQ register-output;
  fstage = faulty stage index for repaired/removed_other classification (-1 for R0).
R0 idx order follows inj_cases.svh cls-0 blocks; C idx order follows c_sample.tsv row order.
Deterministic; no host paths (paths relative to repo root)."""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TSV = ROOT / "campaigns/20261205-lab-rsr-modes/task/c_sample.tsv"
OUT = ROOT / "rsr_modes/sim"
MODES = ("CR", "CV", "LR", "LV", "HR", "HV")

# R0 case counts per mode and (cls0 idx -> nothing else needed; fstage always -1)
R0_COUNT = {"CR": 4, "HR": 2, "CV": 4, "LV": 4, "HV": 4, "LR": 6}


def main():
    # 92 masks
    masks = [m for m in range(8192) if bin(m).count("1") <= 2]
    assert len(masks) == 92, len(masks)
    (OUT / "health_masks_b.txt").write_text(
        "".join("%04x\n" % m for m in masks), encoding="ascii", newline="\n")

    # c_sample rows per mode, in file order
    rows = {m: [] for m in MODES}
    for ln in TSV.read_text(encoding="ascii").splitlines()[1:]:
        if not ln.strip():
            continue
        f = ln.split("\t")
        rows[f[0]].append(int(f[1]))  # stage column

    for mode in MODES:
        lines = ["0 %d -1" % i for i in range(R0_COUNT[mode])]
        for i, st in enumerate(rows[mode]):
            lines.append("1 %d %d" % (i, st))   # CA
            lines.append("2 %d %d" % (i, st))   # CQ
        (OUT / ("stuck_b_%s.txt" % mode)).write_text(
            "\n".join(lines) + "\n", encoding="ascii", newline="\n")
        print("stuck_b_%s.txt: %d R0 + %d C rows" % (mode, R0_COUNT[mode], 2 * len(rows[mode])))
    print("health_masks_b.txt: 92 masks")


if __name__ == "__main__":
    main()

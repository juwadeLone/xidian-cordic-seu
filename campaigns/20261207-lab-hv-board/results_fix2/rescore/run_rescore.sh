#!/bin/bash
set -u
WT=/home/xdu/l/cordic_seu_work/20261207-modes-board-fix/src
WORK=/home/xdu/l/cordic_seu_work/20261207-modes-board-fix/work
OUT=$WORK/fix2/rescore
DRV=$WT/rsr_modes/board/host/run_paper_stats.py
mkdir -p "$OUT/logs"
run_one() {
  local ml=$1 arch=$2 csum=$3 shots=$4 pairs=$5 trials=$6 stim=$7
  local MU=$(echo "$ml" | tr 'a-z' 'A-Z')
  local extra=()
  [ -n "$stim" ] && extra=(--stim-meta "$stim")
  python3 "$DRV" --mode "$MU" --arch "$arch" \
    --census-summary "$csum" --shots-a "$shots" --pairs "$pairs" --shots-b "$trials" \
    "${extra[@]}" --output "$OUT/${ml}_${arch}_stats_x.json" \
    > "$OUT/logs/${ml}_${arch}.log" 2>&1
  echo "$ml $arch rc=$?" | tee -a "$OUT/logs/status.txt"
}
: > "$OUT/logs/status.txt"
pids=()
for ml in cv lr lv hr; do
  MU=$(echo "$ml" | tr 'a-z' 'A-Z')
  run_one "$ml" rsr "$WORK/$MU/census_rsr/targets/census_summary.json" "$WORK/$MU/phase_a_rsr/shots.jsonl" "$WORK/$MU/phase_b_rsr/pairs/phase_b_pairs.tsv" "$WORK/$MU/phase_b_rsr/run/trials.jsonl" "$WORK/stim/$MU/${ml}_meta.json" & pids+=($!)
  # tmrd output is named *_tmrd_stats_new.json below after copy/rename
  run_one "$ml" tmrd "$WORK/$MU/census_tmrd/targets/census_summary.json" "$WORK/$MU/phase_a_tmrd/shots.jsonl" "$WORK/$MU/phase_b_tmrd/pairs/phase_b_pairs.tsv" "$WORK/$MU/phase_b_tmrd/run/trials.jsonl" "" & pids+=($!)
done
# HV: RSR original immutable ledger + CR-full augmentation for the five rerun-confirmed targets;
# TMR-D uses the new-kernel hv_fix campaign.
ORIG=/home/xdu/JuWade_research/cordic_error/modes_board/runs/HV
HVF=$WORK/hv_fix
run_one hv rsr "$ORIG/census_rsr/targets/census_summary.json" "$OUT/hv_inputs/rsr_phase_a_cr_full.jsonl" "$ORIG/phase_b_rsr/pairs/phase_b_pairs.tsv" "$OUT/hv_inputs/rsr_phase_b_cr_full.jsonl" "$WORK/stim/HV/hv_meta.json" & pids+=($!)
run_one hv tmrd "$HVF/census_tmrd/targets/census_summary.json" "$HVF/phase_a_tmrd/shots.jsonl" "$HVF/phase_b_tmrd/pairs/phase_b_pairs.tsv" "$HVF/phase_b_tmrd/run/trials.jsonl" "" & pids+=($!)
rc=0
for p in "${pids[@]}"; do wait "$p" || rc=1; done
# rename tmrd outputs to TASK_fix2 names (rsr already *_rsr_stats_x.json by arch)
for ml in cv lr lv hr hv; do
  [ -f "$OUT/${ml}_tmrd_stats_x.json" ] && mv "$OUT/${ml}_tmrd_stats_x.json" "$OUT/${ml}_tmrd_stats_new.json"
done
echo "RESCORE_ALL rc=$rc" | tee -a "$OUT/logs/status.txt"
exit $rc

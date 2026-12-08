#!/bin/bash
# Multi-mode xsim 2018.3 verification of the modes_board harness (Stage F1).
# Runs tb_modes_harness (7 checks + TIMING_CHECK) for ANY mode against the
# stimulus/reference images produced by gen_mode_stim.py.
#
#   run_xsim_modes.sh <repo> <mode> <stim_dir> <work_dir>
#     repo     : worktree root containing rsr_modes/ (e.g. .../src)
#     mode     : CR | CV | LR | LV | HR | HV
#     stim_dir : directory with <mode>_vec_rom.hex, <mode>_stim_lat{14,15}.{hex,bin},
#                <mode>_ref_{10..13}.bin, <mode>_meta.json
#     work_dir : xsim working directory (created; all logs/artifacts stay here)
set -euo pipefail

REPO="${1:?usage: run_xsim_modes.sh <repo> <mode> <stim_dir> <work_dir>}"
MODE="${2:?mode required}"
STIM="${3:?stim_dir required}"
WORK="${4:?work_dir required}"

export PATH=/tools/Xilinx/Vivado/2018.3/bin:$PATH
ML="$(echo "$MODE" | tr 'A-Z' 'a-z')"
BOARD="$REPO/rsr_modes/board"
K="$REPO/rsr_modes"

META="$STIM/${ML}_meta.json"
[ -f "$META" ] || { echo "FATAL: meta not found: $META"; exit 2; }

# pull run parameters out of <mode>_meta.json (single python3 call)
eval "$(python3 - "$META" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))
i14 = m["images"]["lat14"]; i15 = m["images"]["lat15"]
print(f"ROM_AW={m['rom_aw']}")
print(f"ROM_DEPTH={m['rom_depth']}")
print(f"NREF={m['rom_vectors']}")
print(f"DUAL_OUT={1 if m['dual_out'] else 0}")
print(f"N_SLOTS_14={i14['n_slots']}")
print(f"N_VALID_14={i14['n_valid']}")
print(f"N_SLOTS_15={i15['n_slots']}")
print(f"N_VALID_15={i15['n_valid']}")
PY
)"

mkdir -p "$WORK"
cd "$WORK"
rm -rf xsim.dir xvlog.log xelab.log xsim.log "tb_${ML}.wdb" "tb_${ML}.log"

# MODE is a [15:0] packed-ASCII parameter: pass the 16-bit constant.
case "$MODE" in
  CR) MH=4352 ;; CV) MH=4356 ;; LR) MH=4c52 ;;
  LV) MH=4c56 ;; HR) MH=4852 ;; HV) MH=4856 ;;
  *)  echo "FATAL: unknown mode $MODE"; exit 2 ;;
esac

SD="$STIM"
xvlog -sv -i "$BOARD/rtl" -i "$K/tmr" \
    "$BOARD/sim/tb_modes_harness.sv" \
    "$BOARD/rtl/cseu_run_modes.sv" \
    "$BOARD/rtl/cordic_tmr_modes_diag.sv" \
    "$BOARD/rtl/cordic_tmr_obs.sv" \
    "$K/rtl/cordic_unprot_modes.sv" \
    "$K/rtl/cordic_rsr_modes.sv" \
    "$K/tmr/cordic_tmr_modes.sv" \
    "$K/tmr/tmr_voter.sv" \
    > xvlog.log 2>&1 || { tail -40 xvlog.log; exit 1; }

xelab -debug typical tb_modes_harness -s "tb_${ML}" \
    -generic "MODE=16'h${MH}" \
    -generic "ROM_AW=${ROM_AW}" -generic "ROM_DEPTH=${ROM_DEPTH}" \
    -generic "NREF=${NREF}" -generic "DUAL_OUT=${DUAL_OUT}" \
    -generic "N_SLOTS_14=${N_SLOTS_14}" -generic "N_VALID_14=${N_VALID_14}" \
    -generic "N_SLOTS_15=${N_SLOTS_15}" -generic "N_VALID_15=${N_VALID_15}" \
    -generic "VEC_FILE=${SD}/${ML}_vec_rom.hex" \
    -generic "STIM14=${SD}/${ML}_stim_lat14.hex" \
    -generic "STIM15=${SD}/${ML}_stim_lat15.hex" \
    -generic "REF10_BIN=${SD}/${ML}_ref_10.bin" \
    -generic "REF11_BIN=${SD}/${ML}_ref_11.bin" \
    -generic "REF12_BIN=${SD}/${ML}_ref_12.bin" \
    -generic "REF13_BIN=${SD}/${ML}_ref_13.bin" \
    > xelab.log 2>&1 || { tail -40 xelab.log; exit 1; }

xsim "tb_${ML}" -runall > "xsim_${ML}.log" 2>&1 || true
grep -E "\[CHECK\]|TIMING_CHECK|TB_MODES_HARNESS|FATAL|Error" "xsim_${ML}.log" | tail -60
grep -q "TB_MODES_HARNESS PASS" "xsim_${ML}.log" || { echo "XSIM_${MODE} FAIL (see $WORK/xsim_${ML}.log)"; exit 1; }
echo "XSIM_${MODE} PASS"

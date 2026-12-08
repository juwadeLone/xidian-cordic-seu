#!/bin/bash
# TMR card OOC driver: 9 sequential Vivado 2018.3 out-of-context builds.
#   A0  : v4 anchor, original rsr_v4p/board_v4/vivado/ooc_clean_v4.tcl (unchanged)
#   TC  : cordic_sin_tmr12_tc   (tmr12-v0 d28a44271 sources, $TCSRC, no MODE)
#   TC2 : cordic_sin_tmr12_tc2  (same, no MODE)
#   T-* : cordic_tmr_modes_clean MODE=<CR,CV,LR,LV,HR,HV>
# Usage: run_ooc_tmr.sh <srcdir> <tc_srcdir> <workdir> <results_dir>
# Sequential on purpose (same rationale as P3): OOC results can be sensitive to
# thread count / parallel load; every build uses maxThreads=14.
set -uo pipefail

SRC=$(cd "$1" && pwd)
TCSRC=$(cd "$2" && pwd)
WORK=$(mkdir -p "$3" && cd "$3" && pwd)
RES=$(mkdir -p "$4" && cd "$4" && pwd)
VIVADO=/tools/Xilinx/Vivado/2018.3/bin/vivado
export PATH=/tools/Xilinx/Vivado/2018.3/bin:$PATH
CMDS=$RES/COMMANDS.txt
: > "$CMDS"

run_one() { # id tcl srcdir tclargs...
    local id=$1 tcl=$2 sdir=$3; shift 3
    local dir=$WORK/$id
    mkdir -p "$dir"
    local cmd="$VIVADO -mode batch -nojournal -log $dir/ooc.log -source $tcl -tclargs $sdir $dir 14 $@"
    echo "$cmd" >> "$CMDS"
    echo "=== $id ==="
    ( cd "$WORK" && $cmd )
    local rc=$?
    echo "$id rc=$rc" >> "$CMDS"
    return $rc
}

rc_all=0
run_one A0  "$SRC/rsr_v4p/board_v4/vivado/ooc_clean_v4.tcl" "$SRC/rsr_v4p" || rc_all=1
run_one TC  "$SRC/rsr_modes/tmr/ooc/ooc_tmr.tcl" "$TCSRC" cordic_sin_tmr12_tc  "" || rc_all=1
run_one TC2 "$SRC/rsr_modes/tmr/ooc/ooc_tmr.tcl" "$TCSRC" cordic_sin_tmr12_tc2 "" || rc_all=1
for m in CR CV LR LV HR HV; do
    run_one T-$m "$SRC/rsr_modes/tmr/ooc/ooc_tmr.tcl" "$SRC" cordic_tmr_modes_clean $m || rc_all=1
done
echo "RUN_OOC_TMR_DONE rc_all=$rc_all"
exit $rc_all

#!/bin/bash
# TMRTRIM card OOC driver: 12 sequential Vivado 2018.3 out-of-context builds.
#   TT-<mode> : cordic_tmr_modes_clean MODE=<mode> TRIM=1   (6 builds)
#   TZ-<mode> : cordic_tmr_modes_clean MODE=<mode> TRIM=0   (6 builds, TRIM=0 unchanged check)
# Usage: run_ooc_tmrtrim.sh <srcdir> <workdir> <results_dir>
# Sequential on purpose (same rationale as P3/P4): every build uses maxThreads=14.
set -uo pipefail

SRC=$(cd "$1" && pwd)
WORK=$(mkdir -p "$2" && cd "$2" && pwd)
RES=$(mkdir -p "$3" && cd "$3" && pwd)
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
for m in CR CV LR LV HR HV; do
    run_one TT-$m "$SRC/rsr_modes/tmr/ooc/ooc_tmr.tcl" "$SRC" cordic_tmr_modes_clean $m 1 || rc_all=1
done
for m in CR CV LR LV HR HV; do
    run_one TZ-$m "$SRC/rsr_modes/tmr/ooc/ooc_tmr.tcl" "$SRC" cordic_tmr_modes_clean $m 0 || rc_all=1
done
echo "RUN_OOC_TMRTRIM_DONE rc_all=$rc_all"
exit $rc_all

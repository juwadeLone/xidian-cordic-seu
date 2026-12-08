#!/bin/bash
# P3 six-mode OOC driver: 13 sequential Vivado 2018.3 out-of-context builds.
#   A0   : v4 anchor, original rsr_v4p/board_v4/vivado/ooc_clean_v4.tcl (unchanged)
#   R-*  : cordic_rsr_modes_clean   MODE=<CR,CV,LR,LV,HR,HV>
#   U-*  : cordic_unprot_modes_clean MODE=<CR,CV,LR,LV,HR,HV>
# Usage: run_ooc.sh <srcdir> <workdir> <results_dir>
# Each build runs in its own <workdir>/<ID>/ dir; every command line is appended to
# <results_dir>/COMMANDS.txt. Sequential on purpose: OOC results can be sensitive to
# thread count / parallel load; anchor used maxThreads=14.
set -uo pipefail

SRC=$(cd "$1" && pwd)
WORK=$(mkdir -p "$2" && cd "$2" && pwd)
RES=$(mkdir -p "$3" && cd "$3" && pwd)
VIVADO=/tools/Xilinx/Vivado/2018.3/bin/vivado
export PATH=/tools/Xilinx/Vivado/2018.3/bin:$PATH
CMDS=$RES/COMMANDS.txt
: > "$CMDS"

run_one() { # id tcl tclargs...
    local id=$1; shift
    local dir=$WORK/$id
    mkdir -p "$dir"
    local cmd="$VIVADO -mode batch -nojournal -log $dir/ooc.log -source $1 -tclargs ${@:2}"
    echo "$cmd" >> "$CMDS"
    echo "=== $id ==="
    ( cd "$WORK" && $cmd )
    local rc=$?
    echo "$id rc=$rc" >> "$CMDS"
    return $rc
}

rc_all=0
run_one A0 "$SRC/rsr_v4p/board_v4/vivado/ooc_clean_v4.tcl" "$SRC/rsr_v4p" "$WORK/A0" 14 || rc_all=1
for m in CR CV LR LV HR HV; do
    run_one R-$m "$SRC/rsr_modes/ooc/ooc_modes.tcl" "$SRC" "$WORK/R-$m" 14 cordic_rsr_modes_clean   $m || rc_all=1
    run_one U-$m "$SRC/rsr_modes/ooc/ooc_modes.tcl" "$SRC" "$WORK/U-$m" 14 cordic_unprot_modes_clean $m || rc_all=1
done
echo "RUN_OOC_DONE rc_all=$rc_all"
exit $rc_all

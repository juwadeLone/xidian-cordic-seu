#!/bin/bash
# TMR12 functional gate: variant output bit-exact vs the 12-iteration golden,
# Vivado 2018.3 xsim.  Usage: bash sim/run_tmr12_tb.sh <s|t|tc|tc2|sc> <work dir>
set -u
VARIANT=$1
WORK=$2
REPO=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$WORK"; WORK=$(cd "$WORK" && pwd)
case "$VARIANT" in
    s)  LAT=26; DEFS="-d TMR12_VARIANT_S -d TMR12_LAT=26"; EXTRA="$REPO/rtl/tmr/cordic_sin_tmr12_s.sv" ;;
    t)  LAT=26; DEFS="-d TMR12_VARIANT_T -d TMR12_LAT=26"; EXTRA="$REPO/rtl/tmr/cordic_tmr12_round.sv $REPO/rtl/tmr/cordic_sin_tmr12_tri.sv $REPO/rtl/tmr/cordic_sin_tmr12_t.sv" ;;
    tc) LAT=14; DEFS="-d TMR12_LAT=14";                    EXTRA="$REPO/rtl/tmr/cordic_tmr12_round.sv $REPO/rtl/tmr/cordic_sin_tmr12_tri.sv $REPO/rtl/tmr/cordic_sin_tmr12_tc.sv" ;;
    tc2) LAT=14; DEFS="-d TMR12_VARIANT_TC2 -d TMR12_LAT=14";        EXTRA="$REPO/rtl/tmr/cordic_tmr12_round.sv $REPO/rtl/tmr/cordic_sin_tmr12_tri.sv $REPO/rtl/tmr/cordic_sin_tmr12_tc2.sv" ;;
    sc)  LAT=14; DEFS="-d TMR12_VARIANT_SC -d TMR12_LAT=14";         EXTRA="$REPO/rtl/tmr/cordic_tmr12_round.sv $REPO/rtl/tmr/cordic_sin_tmr12_sc_core.sv $REPO/rtl/tmr/cordic_sin_tmr12_sc.sv" ;;
    *) echo "usage: bash sim/run_tmr12_tb.sh <s|t|tc|tc2|sc> <work dir>"; exit 2 ;;
esac
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) XB=${XILINX_BIN:-C:/Xilinx/Vivado/2018.3/bin}; EXT=.bat; PY=${PY:-python} ;;
    *)                    XB=${XILINX_BIN:-/tools/Xilinx/Vivado/2018.3/bin}; EXT=; PY=${PY:-python3} ;;
esac
"$PY" "$REPO/sim/gen_dut_vectors.py" 12 19 6 12 1 "$WORK" "$LAT" || exit 1
cmp -s "$WORK/expected.hex" "$REPO/model/golden/tmr12_expected.hex" || { echo "GOLDEN_MISMATCH expected.hex != model/golden/tmr12_expected.hex"; exit 1; }
cd "$WORK" || exit 1
"$XB/xvlog$EXT" -sv -i "$WORK" $DEFS \
    "$REPO/rtl/dut/cordic_sin_pipe.sv" \
    "$REPO/rtl/tmr/tmr_voter.sv" \
    "$REPO/rtl/tmr/cordic_sin_tmr.sv" \
    $EXTRA \
    "$REPO/sim/tb_cordic_sin_tmr12.sv" > xvlog.out 2>&1 || { tail -30 xvlog.out; exit 1; }
"$XB/xelab$EXT" -debug off tb_cordic_sin_tmr12 -s tb > xelab.out 2>&1 || { tail -30 xelab.out; exit 1; }
"$XB/xsim$EXT" tb -R > xsim.log 2>&1
grep '^TB_TMR12' xsim.log
grep -q '^TB_TMR12 DONE PASS' xsim.log

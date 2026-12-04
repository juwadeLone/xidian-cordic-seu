#!/bin/bash
# Tc2-D diagnostic RTL gate: output bit-exact vs tmr12 golden; observer healthy quiet;
# domain-stage fault sets the corresponding observation point.  Vivado 2018.3 xsim.
set -u
WORK=$1
REPO=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$WORK"; WORK=$(cd "$WORK" && pwd)
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) XB=${XILINX_BIN:-C:/Xilinx/Vivado/2018.3/bin}; EXT=.bat; PY=${PY:-python} ;;
    *)                    XB=${XILINX_BIN:-/tools/Xilinx/Vivado/2018.3/bin}; EXT=; PY=${PY:-python3} ;;
esac
"$PY" "$REPO/sim/gen_dut_vectors.py" 12 19 6 12 1 "$WORK" 14 || exit 1
cmp -s "$WORK/expected.hex" "$REPO/model/golden/tmr12_expected.hex" || { echo "GOLDEN_MISMATCH"; exit 1; }
cd "$WORK" || exit 1
"$XB/xvlog$EXT" -sv -i "$WORK" -i "$REPO/rtl/tmr" -d TMR12_VARIANT_T -d TMR12_LAT=14 \
    "$REPO/rtl/dut/cordic_sin_pipe.sv" \
    "$REPO/rtl/tmr/tmr_voter.sv" \
    "$REPO/rtl/tmr/cordic_tmr_obs.sv" \
    "$REPO/rtl/tmr/cordic_sin_tmr.sv" \
    "$REPO/rtl/tmr/cordic_tmr12_round.sv" \
    "$REPO/rtl/tmr/cordic_sin_tmr12_tc2_diag.sv" \
    "$REPO/rtl/tmr/cordic_sin_tc2d.sv" \
    "$REPO/sim/tb_tc2d.sv" > xvlog.out 2>&1 || { tail -30 xvlog.out; exit 1; }
"$XB/xelab$EXT" -debug off tb_tc2d -s tb > xelab.out 2>&1 || { tail -30 xelab.out; exit 1; }
"$XB/xsim$EXT" tb -R > xsim.log 2>&1
grep '^TB_TC2D' xsim.log
grep -q '^TB_TC2D DONE PASS' xsim.log

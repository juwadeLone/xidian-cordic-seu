#!/bin/bash
# Gate G1 of the unprotected 12-stage baseline (scheme docs/protection_prestudy/12级无防护基线方案_v0.md section 4):
#   1. constants: rtl/dut/cordic_sin_u12.sv against rtl/tmr/cordic_sin_tmr12_tc2.sv (verbatim) and against
#      model/cordic/spec.py at 12 iterations (sim/check_u12_constants.py);
#   2. RTL: cordic_sin_u12 bit-exact against model/golden/tmr12_expected.hex over all 4,096 phase codes,
#      three ce patterns, latency 14 (sim/tb_cordic_sin_u12.sv), Vivado 2018.3 xsim.
# Usage: bash sim/run_u12_tb.sh <work dir>.  Last line "TB_U12 DONE PASS|FAIL" (from xsim) on success.
set -u
WORK=$1
REPO=$(cd "$(dirname "$0")/.." && pwd)
LAT=14
mkdir -p "$WORK"; WORK=$(cd "$WORK" && pwd)
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) XB=${XILINX_BIN:-C:/Xilinx/Vivado/2018.3/bin}; EXT=.bat; PY=${PY:-python} ;;
    *)                    XB=${XILINX_BIN:-/tools/Xilinx/Vivado/2018.3/bin}; EXT=; PY=${PY:-python3} ;;
esac
"$PY" "$REPO/sim/check_u12_constants.py" "$REPO" | tee "$WORK/constants.txt"
tail -1 "$WORK/constants.txt" | grep -q '^U12_CONSTANTS ok' || { echo "TB_U12 DONE FAIL constants"; exit 1; }
"$PY" "$REPO/sim/gen_dut_vectors.py" 12 19 6 12 1 "$WORK" "$LAT" || exit 1
cmp -s "$WORK/expected.hex" "$REPO/model/golden/tmr12_expected.hex" || { echo "GOLDEN_MISMATCH expected.hex != model/golden/tmr12_expected.hex"; exit 1; }
cd "$WORK" || exit 1
# U12_LAT (14) is the testbench's own default: no -d NAME=VALUE, which the Windows xvlog.bat splits at '='
"$XB/xvlog$EXT" -sv -i "$WORK" \
    "$REPO/rtl/dut/cordic_sin_pipe.sv" \
    "$REPO/rtl/dut/cordic_sin_u12.sv" \
    "$REPO/sim/tb_cordic_sin_u12.sv" > xvlog.out 2>&1 || { tail -30 xvlog.out; exit 1; }
"$XB/xelab$EXT" -debug off tb_cordic_sin_u12 -s tb > xelab.out 2>&1 || { tail -30 xelab.out; exit 1; }
"$XB/xsim$EXT" tb -R > xsim.log 2>&1
grep '^TB_U12' xsim.log
grep -q '^TB_U12 DONE PASS' xsim.log

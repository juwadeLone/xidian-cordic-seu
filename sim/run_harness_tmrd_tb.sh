#!/bin/bash
# End-to-end simulation of the TMR-D diagnostic board top (task 20261121-tmr-d1):
# cseu_tmrd_top = diagnostic TMR DUT + observer + cseu_harness_tmrd (CSET magic, TMR_STAT
# command) + SEM stub.  Vivado 2018.3 xsim.  Same flow as sim/run_harness_tmr_tb.sh;
# the checker adds the TMR-D-specific protocol checks.
#   bash sim/run_harness_tmrd_tb.sh <work dir>
# Environment: XILINX_BIN, PY as in sim/run_dut_tb.sh.  Exit 0 only on HARNESS_TMRD_CHECK PASS.
set -u
REPO=$(cd "$(dirname "$0")/.." && pwd)
WORK=$1
mkdir -p "$WORK"; WORK=$(cd "$WORK" && pwd)
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) XB=${XILINX_BIN:-C:/Xilinx/Vivado/2018.3/bin}; EXT=.bat; PY=${PY:-python} ;;
    *)                    XB=${XILINX_BIN:-/tools/Xilinx/Vivado/2018.3/bin}; EXT=; PY=${PY:-python3} ;;
esac
GLBL="$XB/../data/verilog/src/glbl.v"
"$PY" "$REPO/sim/harness_tmrd_check.py" gen "$WORK" 28 || exit 1   # TMR DUT latency 2*ITER+2
cp "$REPO/model/golden/c1_expected.hex" "$WORK/"
cd "$WORK" || exit 1
rm -f replies.hex xsim.log
"$XB/xvlog$EXT" -sv -d CSEU_SIM -i "$REPO/rtl/tmr" "$REPO/rtl/dut/cordic_sin_pipe.sv" \
    "$REPO/rtl/tmr/tmr_voter.sv" "$REPO/rtl/tmr/cordic_sin_tmr.sv" "$REPO/rtl/tmr/cordic_tmr_obs.sv" \
    "$REPO/rtl/tmr/cordic_sin_tmr_diag.sv" "$REPO/rtl/tmr/cordic_sin_tmr_c1_diag.sv" \
    "$REPO/rtl/harness/uart_rx.sv" "$REPO/rtl/harness/uart_tx.sv" "$REPO/rtl/harness/cseu_run.sv" \
    "$REPO/rtl/harness/cseu_sem_bridge.sv" "$REPO/rtl/harness/cseu_id.sv" "$REPO/rtl/harness/cseu_cmd_tmrd.sv" \
    "$REPO/rtl/harness/cseu_harness_tmrd.sv" "$REPO/rtl/harness/cseu_eth_clk.sv" \
    "$REPO/rtl/harness/cseu_udp_tx.sv" "$REPO/rtl/top/cseu_tmrd_top.sv" \
    "$REPO/third_party/microphase/net/udp_eth_tx.v" \
    "$REPO/third_party/microphase/net/udp_eth_tx_gen_udp_frame.v" \
    "$REPO/third_party/microphase/net/udp_eth_tx_cal_check_sum.v" \
    "$REPO/third_party/microphase/net/eth_tx_crc.v" \
    "$REPO/third_party/microphase/net/gmii_to_rgmii.v" \
    "$REPO/third_party/microphase/net/udp_tx_engine.v" \
    "$REPO/third_party/microphase/net/FWFT_sync_fifo.v" \
    "$XB/../data/ip/xpm/xpm_fifo/hdl/xpm_fifo.sv" \
    "$XB/../data/ip/xpm/xpm_memory/hdl/xpm_memory.sv" \
    "$XB/../data/ip/xpm/xpm_cdc/hdl/xpm_cdc.sv" \
    "$REPO/sim/stubs/sem_wrapper_stub.sv" "$REPO/sim/tb_harness_tmrd.sv" > xvlog.out 2>&1 || { grep -E "ERROR|WARNING" xvlog.out | head -30; exit 1; }
"$XB/xvlog$EXT" "$GLBL" >> xvlog.out 2>&1 || exit 1
"$XB/xelab$EXT" -debug off -L unisims_ver tb_harness_tmrd glbl -s tbhtmrd > xelab.out 2>&1 || { grep -E "ERROR" xelab.out | head -30; exit 1; }
"$XB/xsim$EXT" tbhtmrd -R > xsim.log 2>&1
grep '^TB_HARNESS' xsim.log
"$PY" "$REPO/sim/harness_tmrd_check.py" check "$WORK" 28

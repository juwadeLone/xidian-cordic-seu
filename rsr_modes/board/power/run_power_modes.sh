#!/bin/bash
# modes_board Stage F1: SAIF power estimation for the three builds of ANY mode,
# reproducing the flow of xidian-cordic-seu-export/scripts/campaigns/20261202-u12-power
# (itself the run_power.sh of 20261201-lab-power-v4tc2 run2, D186/D187).
#
#   bash run_power_modes.sh <repo> <mode> <build_unp_dcp> <build_tmr_dcp> <build_rsr_dcp> <out_dir>
#
#    repo   : worktree root containing rsr_modes/ (model/vectors/<MODE>_* refs,
#             board/power/* scripts)
#    mode   : CR | CV | LR | LV | HR | HV
#    dcp    : routed checkpoints for unp / tmr (clean) / rsr tops of this mode
#    out_dir: results root; the xsim/vivado work area lives in <out_dir>/work
#
#    A step A per kind (vivado power_modes.tcl A): explicit pin settings, vectorless
#      reports, u_dut funcsim netlist
#    B step B simulation per kind and stimulus (xsim, post-route functional netlist of
#      u_dut, SAIF of the 28,000-clock window after 2,000 warmup + 200 tail)
#      S1 = pseudo-random stimulus (STIM_KIND=1), S2 = stepped (STIM_KIND=2) -- CR naming
#    C step B power per kind (vivado power_modes.tcl B): read_saif S1 and S2, reports
#    D parse (parse_power_modes.py) -> report/power_summary.tsv, tb_summary.tsv,
#      power_summary.json, summary.txt  (S1/S2 reported separately, max() per D188)
#
# Environment: VIVADO (default /tools/Xilinx/Vivado/2018.3/bin/vivado; xvlog/xelab/xsim
# from the same bin directory), PY (default python3), S2_STEP (default 1; set 17
# for the HR CR-alignment rerun of TASK_fix2).  Fixed: WARM 2000, WIN 28000,
# TAIL 200 cycles (same as the reference card).  One line per step in steps.log; the
# last is PWR DONE ok | FAIL <why>.
set -u
export LC_ALL=C
export PYTHONDONTWRITEBYTECODE=1

REPO=$1; MODE=$2; DCP_UNP=$3; DCP_TMR=$4; DCP_RSR=$5; OUT=$6
VIVADO=${VIVADO:-/tools/Xilinx/Vivado/2018.3/bin/vivado}
VBIN=$(dirname "$VIVADO"); VROOT=$(dirname "$VBIN")
PY=${PY:-python3}
WARM=2000; WIN=28000; TAIL=200
S2_STEP=${S2_STEP:-1}
KINDS="unp tmr rsr"
export PW_KINDS="$KINDS"

MU=$(echo "$MODE" | tr 'a-z' 'A-Z')
ML=$(echo "$MODE" | tr 'A-Z' 'a-z')
RSR=$REPO/rsr_modes
PW=$RSR/board/power
TB=$PW/tb_power_modes.sv
VEC_DIR=$RSR/model/vectors
VEC_TXT=$VEC_DIR/${MU}_vectors.txt
REF12=$VEC_DIR/${MU}_ref_12.hex
REF13=$VEC_DIR/${MU}_ref_13.hex

OUT=$(cd "$OUT" 2>/dev/null && pwd || echo "$OUT")
WORK=$OUT/work
mkdir -p "$OUT/env" "$OUT/A" "$OUT/B" "$OUT/sim" "$OUT/report" "$WORK"
E=$OUT/env
: > "$OUT/steps.log"
step() { echo "$(date -u +%FT%TZ) $*" | tee -a "$OUT/steps.log"; }
finish() { step "PWR DONE $*"; [ "$1" = ok ] && exit 0 || exit 1; }

# vector count + dual-output flag from the mode's model vectors (no hardcoding)
NVEC=$(wc -l < "$VEC_TXT" | tr -d ' ')
case "$MODE" in CV|HR|HV) DUAL=1 ;; *) DUAL=0 ;; esac
VECROM=$WORK/${ML}_vec_rom.hex   # generated below from <ML>_vectors.txt

step "start; mode $MODE nvec $NVEC dual $DUAL s2_step $S2_STEP; vivado $VIVADO; python $PY; work $WORK; host $(hostname)"

# 1 environment
cd "$WORK" || finish FAIL "work directory"
{
    "$VIVADO" -version 2>&1 | head -3
    "$VBIN/xvlog" -version 2>&1 | head -2
    "$PY" --version 2>&1
    ls -l "$VEC_TXT" "$REF12" "$REF13" "$TB"
    sha256sum "$VEC_TXT" "$REF12" "$REF13" "$TB" "$PW/power_modes.tcl" "$PW/sim_saif.tcl"
    nproc
    ls -d "$VROOT/data/xsim/verilog/unisims_ver" "$VROOT/data/verilog/src/glbl.v" 2>&1
} > "$E/environment.txt" 2>&1
step "1 env: $(grep -m1 Vivado "$E/environment.txt" || true) | cores $(nproc)"
[ -f "$VROOT/data/verilog/src/glbl.v" ] || finish FAIL "glbl.v not found under $VROOT"

# vec_rom.hex {x,y,z} 36-bit, one word per vector, straight from model vectors
"$PY" - "$VEC_TXT" "$VECROM" <<'PYEOF'
import sys
src, dst = sys.argv[1], sys.argv[2]
with open(src) as f, open(dst, "w") as o:
    for ln in f:
        t = ln.split()
        if not t:
            continue
        x, y, z = (int(t[i], 16) & 0xFFF for i in range(3))
        o.write("%09x\n" % ((x << 24) | (y << 12) | z))
PYEOF
[ -s "$VECROM" ] || finish FAIL "vec_rom generation failed"

# 2 input checkpoints: exist + SHA-256
: > "$E/inputs.txt"
declare -A DCP
DCP[unp]=$DCP_UNP; DCP[tmr]=$DCP_TMR; DCP[rsr]=$DCP_RSR
for k in $KINDS; do
    f=${DCP[$k]}
    [ -f "$f" ] || finish FAIL "checkpoint $k missing: $f"
    h=$(sha256sum "$f" | cut -d' ' -f1)
    echo -e "$k\t$f\t$(stat -c %s "$f")\t$h" >> "$E/inputs.txt"
    step "2 $k dcp sha256 ${h:0:16} $f"
done
for f in "$REF12" "$REF13"; do [ -f "$f" ] || finish FAIL "input $f missing"; done

# 3 step A + netlists
for k in $KINDS; do
    d=$WORK/A/$k; mkdir -p "$d" "$OUT/A/$k"
    ( cd "$d" && "$VIVADO" -mode batch -nojournal -log "$d/vivado_A.log" -source "$PW/power_modes.tcl" \
        -tclargs A "$k" "${DCP[$k]}" "$d" "$d/dut_$k.v" ) > "$d/vivado_A.console.txt" 2>&1
    rc=$?
    for f in vivado_A.console.txt pins.tsv pins_activity.rpt power_full.rpt power_full.xml power_zero.rpt; do
        [ -f "$d/$f" ] && cp "$d/$f" "$OUT/A/$k/"
    done
    [ -f "$d/power_full.rpx" ] && cp "$d/power_full.rpx" "$OUT/A/$k/"
    grep -h '^PWR' "$d/vivado_A.console.txt" > "$OUT/A/$k/pwr_lines.txt"
    MOD=$(awk '$2 == "A" && $3 == "netlist" { print $6 }' "$OUT/A/$k/pwr_lines.txt")
    step "3 A $k rc=$rc $(grep -h 'pins_ok\|STOP\|done' "$OUT/A/$k/pwr_lines.txt" | tr '\n' ';') module ${MOD:-none}"
    grep -q '^PWR A done ok' "$OUT/A/$k/pwr_lines.txt" || finish FAIL "step A $k did not finish (see A/$k)"
    echo "$MOD" > "$WORK/A/$k/module.txt"
    echo -e "$k\t$d/dut_$k.v\t$(stat -c %s "$d/dut_$k.v")\t$(sha256sum "$d/dut_$k.v" | cut -d' ' -f1)" >> "$OUT/A/netlists.tsv"
done

# 4 step B simulations: one compile per (kind, stimulus); STIM_KIND 1 = S1
#    pseudo-random, 2 = S2 stepped (CR naming), SAIF of the 28,000-clock window
#    after 2,000 warmup + 200 tail.
for k in $KINDS; do
    MOD=$(cat "$WORK/A/$k/module.txt")
    case $k in unp) D=KIND_UNP;; tmr) D=KIND_TMR;; rsr) D=KIND_RSR;; esac
    XP=lopt
    NX=$(awk -v m="$MOD" -v p="$XP" '$1 == "module" { f = ($2 == m || $2 == m "(") }
        f && $0 ~ ("^[[:space:]]*input[[:space:]]+" p "[[:space:]]*;") { n++ } END { print n + 0 }' "$WORK/A/$k/dut_$k.v")
    [ "$NX" -le 1 ] || finish FAIL "netlist $k: input $XP declared $NX times in module $MOD"
    [ "$NX" = "1" ] && X=HAS_LOPT || X=NO_EXTRA_PIN
    step "4 netlist $k module $MOD input $XP declared $NX -> $X"
    for n in 1 2; do
        s=$WORK/sim/${k}_S$n; mkdir -p "$s"
        printf '`define %s\n`define DUT_MOD %s\n`define %s\n' "$D" "$MOD" "$X" > "$s/cfg.svh"
    # clk_repN_alias appears only when opt_design aliases the clock; detect per netlist
    CR=$(awk -v m="$MOD" -v p=clk_repN_alias '$1 == "module" { f = ($2 == m || $2 == m "(") }
        f && $0 ~ ("^[[:space:]]*input[[:space:]]+" p "[[:space:]]*;") { n++ } END { print n + 0 }' "$WORK/A/$k/dut_$k.v")
    [ "$CR" -le 1 ] || finish FAIL "netlist $k: input clk_repN_alias declared $CR times"
    [ "$CR" = "1" ] && printf '`define HAS_CLKREP\n' >> "$s/cfg.svh"
        ( cd "$s" && "$VBIN/xvlog" -sv "$WORK/A/$k/dut_$k.v" "$VROOT/data/verilog/src/glbl.v" "$s/cfg.svh" "$TB" \
            > xvlog.txt 2>&1 && "$VBIN/xelab" -debug typical -L unisims_ver -L secureip -timescale 1ns/1ps \
            -s snap -generic "NVEC=${NVEC}" -generic "ROM_N=${NVEC}" -generic "DUAL_OUT=${DUAL}" \
            -generic "VEC_FILE=${VECROM}" -generic "REF12_FILE=${REF12}" -generic "REF13_FILE=${REF13}" \
            -generic "STIM_KIND=${n}" -generic "S2_STEP=${S2_STEP}" \
            work.tb work.glbl > xelab.txt 2>&1 )
        rc=$?
        cp "$s/cfg.svh" "$OUT/sim/${k}_S${n}_cfg.svh"
        tail -40 "$s/xvlog.txt" > "$OUT/sim/${k}_S${n}_xvlog_tail.txt"; tail -40 "$s/xelab.txt" > "$OUT/sim/${k}_S${n}_xelab_tail.txt" 2>/dev/null
        step "4 compile $k S$n rc=$rc module $MOD"
        [ $rc -eq 0 ] || finish FAIL "compile $k S$n (see sim/${k}_S${n}_xvlog_tail.txt, ${k}_S${n}_xelab_tail.txt)"
        printf -- "-testplusarg warm=%s\n-testplusarg win=%s\n-testplusarg tail=%s\n" \
            "$WARM" "$WIN" "$TAIL" > "$s/args_S$n.txt"
        ( cd "$s" && PW_T0_NS=$((10 * (11 + WARM))) PW_TW_NS=$((10 * WIN)) PW_SAIF="$s/${k}_S$n.saif" \
            "$VBIN/xsim" snap -f "args_S$n.txt" -tclbatch "$PW/sim_saif.tcl" ) > "$s/${k}_S$n.xsim.txt" 2>&1
        rc=$?
        cp "$s/${k}_S$n.xsim.txt" "$s/args_S$n.txt" "$OUT/sim/" 2>/dev/null
        mv "$OUT/sim/args_S$n.txt" "$OUT/sim/${k}_S${n}_args.txt"
        step "4 sim $k S$n rc=$rc $(grep -h 'PWRTB counts\|PWRTB rsr\|PWRTB RESULT\|PWSIM saif_closed' "$s/${k}_S$n.xsim.txt" | tr '\n' ';')"
        grep -q '^PWRTB RESULT ok' "$s/${k}_S$n.xsim.txt" || finish FAIL "bench $k S$n not ok (see sim/${k}_S$n.xsim.txt)"
        [ -s "$s/${k}_S$n.saif" ] || finish FAIL "no SAIF for $k S$n"
        # xelab -generic annotates top instance name as tb\(NVEC=...) or \tb(NVEC=...) in SAIF; normalize to tb
        sed -i -E 's/\(INSTANCE[[:space:]]+\\?tb\\?\([^)]*\)/(INSTANCE tb/' "$s/${k}_S$n.saif"
    done
done

# 5 step B power
for k in $KINDS; do
    d=$WORK/B/$k; mkdir -p "$d" "$OUT/B/$k"
    ( cd "$d" && "$VIVADO" -mode batch -nojournal -log "$d/vivado_B.log" -source "$PW/power_modes.tcl" \
        -tclargs B "$k" "${DCP[$k]}" "$d" "$WORK/sim/${k}_S1/${k}_S1.saif" "$WORK/sim/${k}_S2/${k}_S2.saif" ) \
        > "$d/vivado_B.console.txt" 2>&1
    rc=$?
    cp "$d/vivado_B.console.txt" "$OUT/B/$k/"
    grep -h '^PWR' "$d/vivado_B.console.txt" > "$OUT/B/$k/pwr_lines.txt"
    grep -h 'Power 33-\|read_saif' "$d/vivado_B.log" > "$OUT/B/$k/read_saif_messages.txt" 2>/dev/null
    for n in 1 2; do
        mkdir -p "$OUT/B/$k/S$n"
        for f in power_full.rpt power_full.xml power_full.rpx power_zero.rpt saif_unmatched.txt; do
            [ -f "$d/S$n/$f" ] && cp "$d/S$n/$f" "$OUT/B/$k/S$n/"
        done
    done
    step "5 B $k rc=$rc $(grep -h 'dut_signal\|STOP\|unsupported\|done' "$OUT/B/$k/pwr_lines.txt" | tr '\n' ';')"
    grep -q '^PWR B done ok' "$OUT/B/$k/pwr_lines.txt" || finish FAIL "step B $k did not finish (see B/$k)"
done

# 6 parse
PW_WIN=$WIN "$PY" -I "$PW/parse_power_modes.py" "$OUT" > "$OUT/report/parse_console.txt" 2>&1
rc=$?
step "6 parse rc=$rc"
[ $rc -eq 0 ] || finish FAIL "parse_power_modes.py failed (see report/parse_console.txt)"

step "PWR DONE ok"
exit 0

#!/bin/bash
# Task 20261202-u12-power: power of the unprotected 12-stage baseline (cseu_u12_top, kind unp12), scheme
# docs/protection_prestudy/12级无防护基线方案_v0.md section 6.  The run_power.sh of task 20261201-lab-power-v4tc2 run2
# (D186, D187) with: one design (unp12, checkpoint of task 20261202-u12-build), ref_12 = model/golden/tmr12_expected.hex
# (byte-equal to rsr_v4p/sim/vectors_v2/ref_12.hex, SHA-256 22208d05..), and a step 0: the pin query of task
# 20261201-lab-power-pinq (pins_query.tcl, byte copy) on this checkpoint, which decides PWR_LOPT.
# Read-only on the checkpoint: NO synthesis, NO implementation, NO board operation, nothing written to any .dcp.
#
#   bash run_u12_power.sh <repo at the task commit> <results dir> <work dir>   (checkpoint: inputs.txt)
#
#    0 pin query: u_dut pins outside the port table may only be "lopt"; if present, its flat net must be
#      phy_rst_b_o_OBUF with the single leaf driver por_cnt_reg[15]/Q (as unp in pinq run2) -> PWR_LOPT=1, else stop.
#      Any "PQ missing_expected" (an expected port without a u_dut pin) also stops here: this card overrides the
#      "recorded, not a stop" note in the copied pins_query.tcl, which stays a byte copy.
#
# Environment: VIVADO (default /tools/Xilinx/Vivado/2018.3/bin/vivado; xvlog/xelab/xsim from the same bin directory),
# PY (default ~/l/cordic_seu_work/venv/bin/python).  Fixed: WARM 2000, WIN 28000, TAIL 200 cycles (card section 3).
# One line per step in <results dir>/steps.log; the last is PWR DONE ok | FAIL <why>.
#    1 manifest                     2 environment
#    3 input checkpoints: exist + SHA-256 (any mismatch -> stop)      4 reference tables (ref_12 / ref_13 / C1 golden)
#    5 step A per design (vivado power.tcl A): explicit pin settings, reports, u_dut funcsim netlist
#    6 step B simulation per design and stimulus (xsim, post-route functional netlist of u_dut, SAIF of the window);
#      bench verdict FAIL -> stop (no power from a failed simulation)
#    7 step B power per design (vivado power.tcl B): read_saif S1 and S2, reports
#    8 parse (parse_power.py) -> report/power_summary.tsv, tb_summary.tsv, summary.txt
#    9 large files: SAIF gzip copied in if <= 20 MB (else path + SHA-256 only); netlists path + SHA-256 only
#   10 hygiene (no results file > 50 MB)      11 results MANIFEST.sha256 (also on an early stop)
set -u
export LC_ALL=C
export PYTHONDONTWRITEBYTECODE=1
REPO=$(cd "$1" && pwd); OUT=$2; WORK=$3
VIVADO=${VIVADO:-/tools/Xilinx/Vivado/2018.3/bin/vivado}
VBIN=$(dirname "$VIVADO"); VROOT=$(dirname "$VBIN")
PY=${PY:-$HOME/l/cordic_seu_work/venv/bin/python}
WARM=2000; WIN=28000; TAIL=200
TASKREL=campaigns/20261202-u12-power/task
T=$REPO/$TASKREL
KINDS="unp12"
export PW_KINDS="$KINDS"
declare -A DCP SHA
# checkpoint path and SHA-256 from the hashed inputs.txt of this task (TASK.md section 2), not from the operator
inp() { awk -F'\t' -v k="$1" '$1 == k { print $2 }' "$T/inputs.txt"; }
DCP[unp12]=$(inp DCP_U12); DCP[unp12]=${DCP[unp12]/#\~/$HOME}
SHA[unp12]=$(inp SHA_U12)
[[ "${SHA[unp12]}" =~ ^[0-9a-f]{64}$ ]] && [ -n "${DCP[unp12]}" ] && [ "${DCP[unp12]}" != PLACEHOLDER ] \
    || { echo "inputs.txt not filled (DCP_U12 / SHA_U12): card not ready for dispatch"; exit 64; }
# ref_12 = model/golden/tmr12_expected.hex; the bench also loads a ref13 table (unused for unp12): c1_expected.hex
REF12=$REPO/model/golden/tmr12_expected.hex
REF13=$REPO/model/golden/c1_expected.hex
REF12_SHA=22208d0547259bbe50c6a962883fb4e859332f40b301100ed287ad093a6092d4
REF13_SHA=9aca9e5fcb561314190211ceaa9d15da7ef841d26768567c195ce13649cf9a8c

mkdir -p "$OUT/env" "$OUT/pinq" "$OUT/A" "$OUT/B" "$OUT/sim" "$OUT/report" "$WORK"
OUT=$(cd "$OUT" && pwd); WORK=$(cd "$WORK" && pwd)
E=$OUT/env
: > "$OUT/steps.log"
step() { echo "$(date -u +%FT%TZ) $*" | tee -a "$OUT/steps.log"; }
manifest_out() { ( cd "$OUT" && find . -type f ! -name MANIFEST.sha256 | LC_ALL=C sort | sed 's|^\./||' \
                   | xargs -r -d '\n' sha256sum ) > "$OUT/MANIFEST.sha256"; }
finish() { step "PWR DONE $*"; manifest_out; [ "$1" = ok ] && exit 0 || exit 1; }

step "start; repo $REPO; head $(git -C "$REPO" rev-parse HEAD); vivado $VIVADO; python $PY; work $WORK; host $(hostname)"

# 1 manifest (paths relative to the repository root)
( cd "$REPO" && sha256sum -c "$TASKREL/MANIFEST.sha256" ) > "$E/check_manifest.txt" 2>&1
rc=$?
step "1 manifest rc=$rc ($(grep -c ': OK$' "$E/check_manifest.txt") files OK)"
[ $rc -eq 0 ] || finish FAIL "hash mismatch, see env/check_manifest.txt"

# 2 environment
cd "$WORK" || finish FAIL "work directory"
{
    "$VIVADO" -version 2>&1 | head -3
    "$VBIN/xvlog" -version 2>&1 | head -2
    "$PY" --version 2>&1
    git -C "$REPO" rev-parse HEAD
    git -C "$REPO" status --short
    df -h "$WORK" | tail -1
    nproc
    ls -d "$VROOT/data/xsim/verilog/unisims_ver" "$VROOT/data/verilog/src/glbl.v" 2>&1
} > "$E/environment.txt" 2>&1
step "2 env: $(grep -m1 'Vivado' "$E/environment.txt" || true) | $(grep -m1 'Python' "$E/environment.txt" || true) | cores $(nproc)"
[ -f "$VROOT/data/verilog/src/glbl.v" ] || finish FAIL "glbl.v not found under $VROOT"
"$PY" -I -c "import os, re, sys" > /dev/null 2>&1 || finish FAIL "python $PY not usable (needed at step 8)"

# 3 input checkpoints (read only)
: > "$E/inputs.txt"
for k in $KINDS; do
    f=${DCP[$k]}
    if [ -f "$f" ]; then
        h=$(sha256sum "$f" | cut -d' ' -f1)
        echo -e "$k\t$f\t$(stat -c %s "$f")\t$(stat -c %y "$f")\t$h\texpect ${SHA[$k]}" >> "$E/inputs.txt"
    else
        h=missing
        echo -e "$k\t$f\tmissing\t-\t-\texpect ${SHA[$k]}" >> "$E/inputs.txt"
    fi
    step "3 $k ${h:0:16} (expect ${SHA[$k]:0:16}) $f"
    [ "$h" = "${SHA[$k]}" ] || finish FAIL "checkpoint $k missing or SHA-256 differs (do NOT rebuild; report)"
done

# 4 reference tables: ref_12 = model/golden/tmr12_expected.hex; ref_13 = model/golden/c1_expected.hex (loaded, unused)
H12=$(sha256sum "$REF12" | cut -d' ' -f1); H13=$(sha256sum "$REF13" | cut -d' ' -f1)
cmp -s "$REF13" "$REPO/model/golden/c1_expected.hex"; C13=$?
step "4 ref_12 ${H12:0:16} ref_13 ${H13:0:16} ref_13 == c1_expected: $([ $C13 -eq 0 ] && echo yes || echo NO)"
{ [ "$H12" = "$REF12_SHA" ] && [ "$H13" = "$REF13_SHA" ] && [ $C13 -eq 0 ]; } || finish FAIL "reference tables differ"

# 0 (after 4) pin query of the checkpoint (read-only; pins_query.tcl of task 20261201-lab-power-pinq, byte copy)
q=$WORK/pinq; mkdir -p "$q"
( cd "$q" && "$VIVADO" -mode batch -nojournal -log "$q/vivado.log" -source "$T/pins_query.tcl" \
    -tclargs unp12 "${DCP[unp12]}" "$q" ) > "$q/vivado.console.txt" 2>&1
rc=$?
grep '^PQ ' "$q/vivado.console.txt" > "$OUT/pinq/pq_lines.txt"
for f in pins_all.tsv cones.txt lopt_loads.txt; do [ -f "$q/$f" ] && cp "$q/$f" "$OUT/pinq/"; done
OTHER=$(awk '$2 == "other_pin" { print $3 }' "$OUT/pinq/pq_lines.txt" | sort | tr '\n' ' ')
step "0 pin query rc=$rc other pins: ${OTHER:-none}; $(grep -h 'PQ pins\|PQ missing_expected\|PQ done\|PQ STOP' "$OUT/pinq/pq_lines.txt" | tr '\n' ';')"
grep -q '^PQ done ok' "$OUT/pinq/pq_lines.txt" || finish FAIL "pin query did not finish (see pinq/)"
grep -q '^PQ missing_expected' "$OUT/pinq/pq_lines.txt" && finish FAIL "pin query: an expected port is missing (see pinq/)"
case "$OTHER" in
  "") PWR_LOPT=0 ;;
  "lopt ")
    LR=$(awk -F'\t' '$1 == "lopt" { print $6 "|" $8 }' "$OUT/pinq/pins_all.tsv")
    step "0 lopt flat_net|leaf_drivers = $LR"
    [ "$LR" = "phy_rst_b_o_OBUF|por_cnt_reg[15]/Q" ] || finish FAIL "lopt is not the por_cnt_reg[15]/Q reset net (report; card to be revised)"
    PWR_LOPT=1 ;;
  *) finish FAIL "u_dut pins outside the table other than lopt: $OTHER (report; card to be revised)" ;;
esac
export PWR_LOPT
step "0 PWR_LOPT=$PWR_LOPT"

# 5 step A + netlists
for k in $KINDS; do
    d=$WORK/A/$k; mkdir -p "$d" "$OUT/A/$k"
    ( cd "$d" && "$VIVADO" -mode batch -nojournal -log "$d/vivado_A.log" -source "$T/power.tcl" \
        -tclargs A "$k" "${DCP[$k]}" "$d" "$d/dut_$k.v" ) > "$d/vivado_A.console.txt" 2>&1
    rc=$?
    for f in vivado_A.console.txt pins.tsv pins_activity.rpt power_full.rpt power_full.xml power_zero.rpt; do
        [ -f "$d/$f" ] && cp "$d/$f" "$OUT/A/$k/"
    done
    [ -f "$d/power_full.rpx" ] && cp "$d/power_full.rpx" "$OUT/A/$k/"
    grep -h '^PWR' "$d/vivado_A.console.txt" > "$OUT/A/$k/pwr_lines.txt"
    MOD=$(awk '$2 == "A" && $3 == "netlist" { print $6 }' "$OUT/A/$k/pwr_lines.txt")
    step "5 A $k rc=$rc $(grep -h 'pins_ok\|STOP\|done' "$OUT/A/$k/pwr_lines.txt" | tr '\n' ';') module ${MOD:-none}"
    grep -q '^PWR A done ok' "$OUT/A/$k/pwr_lines.txt" || finish FAIL "step A $k did not finish (see A/$k)"
    echo "$MOD" > "$WORK/A/$k/module.txt"
    echo -e "$k\t$d/dut_$k.v\t$(stat -c %s "$d/dut_$k.v")\t$(sha256sum "$d/dut_$k.v" | cut -d' ' -f1)" >> "$OUT/A/netlists.tsv"
done

# 6 step B simulations (one compile per design; S1 and S2 from the same snapshot)
for k in $KINDS; do
    s=$WORK/sim/$k; mkdir -p "$s"
    # extra u_dut input that opt_design added (pin query 20261201-lab-power-pinq run2): unp/rsr lopt, tc2 clk_repN_alias
    case $k in unp) D=KIND_UNP; X=HAS_LOPT; XP=lopt;; tc2) D=KIND_TC2; X=HAS_CLKREP; XP=clk_repN_alias;;
               rsr) D=KIND_RSR; X=HAS_LOPT; XP=lopt;; unp12) D=KIND_UNP12; X=HAS_LOPT; XP=lopt;; esac
    # unp12 without the lopt pin: no extra input; the netlist must then declare none
    NWANT=1
    if [ "$k" = unp12 ] && [ "$PWR_LOPT" = 0 ]; then X=NO_EXTRA_PIN; NWANT=0; fi
    MOD=$(cat "$WORK/A/$k/module.txt")
    # the top module of the netlist ($MOD) must declare exactly that extra input (power.tcl A already checked the
    # pin set on the .dcp); kept submodules below u_dut may declare a port of the same name, they are not counted
    NX=$(awk -v m="$MOD" -v p="$XP" '$1 == "module" { f = ($2 == m || $2 == m "(") }
        f && $0 ~ ("^[[:space:]]*input[[:space:]]+" p "[[:space:]]*;") { n++ } END { print n + 0 }' "$WORK/A/$k/dut_$k.v")
    NA=$(grep -cE "^[[:space:]]*input[[:space:]]+$XP[[:space:]]*;" "$WORK/A/$k/dut_$k.v")
    step "6 netlist $k module $MOD input $XP declared $NX (whole file $NA)"
    [ "$NX" = "$NWANT" ] || finish FAIL "netlist $k: input $XP declared $NX times in module $MOD (expected $NWANT)"
    printf '`define %s\n`define DUT_MOD %s\n`define %s\n' "$D" "$MOD" "$X" > "$s/cfg.svh"
    ( cd "$s" && "$VBIN/xvlog" -sv "$WORK/A/$k/dut_$k.v" "$VROOT/data/verilog/src/glbl.v" cfg.svh "$T/tb_power.sv" \
        > xvlog.txt 2>&1 && "$VBIN/xelab" -debug typical -L unisims_ver -L secureip -timescale 1ns/1ps \
        -s snap work.tb work.glbl > xelab.txt 2>&1 )
    rc=$?
    cp "$s/cfg.svh" "$OUT/sim/${k}_cfg.svh"
    tail -40 "$s/xvlog.txt" > "$OUT/sim/${k}_xvlog_tail.txt"; tail -40 "$s/xelab.txt" > "$OUT/sim/${k}_xelab_tail.txt" 2>/dev/null
    step "6 compile $k rc=$rc module $MOD"
    [ $rc -eq 0 ] || finish FAIL "compile $k (see sim/${k}_xvlog_tail.txt, ${k}_xelab_tail.txt)"
    for n in 1 2; do
        printf -- "-testplusarg seq=%s\n-testplusarg warm=%s\n-testplusarg win=%s\n-testplusarg tail=%s\n-testplusarg ref12=%s\n-testplusarg ref13=%s\n" \
            "$n" "$WARM" "$WIN" "$TAIL" "$REF12" "$REF13" > "$s/args_S$n.txt"
        ( cd "$s" && PW_T0_NS=$((10 * (11 + WARM))) PW_TW_NS=$((10 * WIN)) PW_SAIF="$s/${k}_S$n.saif" \
            "$VBIN/xsim" snap -f "args_S$n.txt" -tclbatch "$T/sim_saif.tcl" ) > "$s/${k}_S$n.xsim.txt" 2>&1
        rc=$?
        cp "$s/${k}_S$n.xsim.txt" "$s/args_S$n.txt" "$OUT/sim/" 2>/dev/null
        mv "$OUT/sim/args_S$n.txt" "$OUT/sim/${k}_args_S$n.txt"
        step "6 sim $k S$n rc=$rc $(grep -h 'PWRTB counts\|PWRTB rsr\|PWRTB RESULT\|PWSIM saif_closed' "$s/${k}_S$n.xsim.txt" | tr '\n' ';')"
        grep -q '^PWRTB RESULT ok' "$s/${k}_S$n.xsim.txt" || finish FAIL "bench $k S$n not ok (see sim/${k}_S$n.xsim.txt)"
        [ -s "$s/${k}_S$n.saif" ] || finish FAIL "no SAIF for $k S$n"
    done
done

# 7 step B power
for k in $KINDS; do
    d=$WORK/B/$k; mkdir -p "$d" "$OUT/B/$k"
    ( cd "$d" && "$VIVADO" -mode batch -nojournal -log "$d/vivado_B.log" -source "$T/power.tcl" \
        -tclargs B "$k" "${DCP[$k]}" "$d" "$WORK/sim/$k/${k}_S1.saif" "$WORK/sim/$k/${k}_S2.saif" ) \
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
    step "7 B $k rc=$rc $(grep -h 'dut_signal\|STOP\|unsupported\|done' "$OUT/B/$k/pwr_lines.txt" | tr '\n' ';')"
    grep -q '^PWR B done ok' "$OUT/B/$k/pwr_lines.txt" || finish FAIL "step B $k did not finish (see B/$k)"
done

# 8 parse
PW_WIN=$WIN "$PY" -I "$T/parse_power.py" "$OUT" > "$OUT/report/parse_console.txt" 2>&1
rc=$?
step "8 parse rc=$rc"
[ $rc -eq 0 ] || finish FAIL "parse_power.py failed (see report/parse_console.txt)"

# 9 large files: SAIF (gzip copy if <= 20 MB), netlists (path + SHA-256 only)
: > "$OUT/sim/saif_files.tsv"
for k in $KINDS; do
    for n in 1 2; do
        f=$WORK/sim/$k/${k}_S$n.saif
        gzip -nc "$f" > "$WORK/sim/$k/${k}_S$n.saif.gz"
        gz=$(stat -c %s "$WORK/sim/$k/${k}_S$n.saif.gz")
        if [ "$gz" -le 20000000 ]; then cp "$WORK/sim/$k/${k}_S$n.saif.gz" "$OUT/sim/"; kept=pushed; else kept=host_only; fi
        echo -e "$k\tS$n\t$f\t$(stat -c %s "$f")\t$(sha256sum "$f" | cut -d' ' -f1)\tgz $gz\t$kept" >> "$OUT/sim/saif_files.tsv"
    done
done
step "9 saif $(awk -F'\t' '{ print $1 "_" $2 " " $7 }' "$OUT/sim/saif_files.tsv" | tr '\n' ';')"
# files kept on this host only (full logs): path, size, SHA-256
: > "$OUT/env/host_files.tsv"
for f in "$WORK"/A/*/vivado_A.log "$WORK"/B/*/vivado_B.log "$WORK"/sim/*/xvlog.txt "$WORK"/sim/*/xelab.txt; do
    [ -f "$f" ] && echo -e "$f\t$(stat -c %s "$f")\t$(sha256sum "$f" | cut -d' ' -f1)" >> "$OUT/env/host_files.tsv"
done
step "9 host-only logs recorded: $(wc -l < "$OUT/env/host_files.tsv")"

# 10 hygiene
BIG=$(find "$OUT" -type f -size +50M | tr '\n' ' ')
step "10 results $(du -sh "$OUT" | cut -f1); files over 50 MB: ${BIG:-none}"
[ -z "$BIG" ] || finish FAIL "results file over 50 MB: $BIG"
finish ok

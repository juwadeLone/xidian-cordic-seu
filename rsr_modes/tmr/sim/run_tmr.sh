#!/bin/bash
# run_tmr.sh -- official sim campaign for task 20261206-lab-rsr-modes-tmr
#   bash rsr_modes/tmr/sim/run_tmr.sh <health|inj|lat|all> <out_dir> <work_root>
#
#   health : H0 xelab (tb_tmr_modes + tb_unprot_lat, 6 modes) + H1 full-vector
#            health runs (NVEC=0, OOR=1 for CV/LV/HV) -> H1_<MODE>.log,
#            H2 unprot latency runs (NVEC=64) -> H2_unp_<MODE>.log.
#            TMR latency comes from the H1 verdict line (lat=<n>).
#   inj    : all injection rows from inj_cases_tmr.tsv (NVEC=4096, OOR=0,
#            INJ_FB=0) -> inj_<MODE>_r<row>.log, plus inj_table.tsv.
#   lat    : alias for the H2 part only (unprot latency, NVEC=64).
#   all    : health then inj.
#
# Every mode gets its own xsim work dir under <work_root> (no xsim.dir
# clobbering).  Vivado 2018.3 must be on PATH (/tools/Xilinx/Vivado/2018.3/bin).
set -uo pipefail

SEG="${1:-all}"
OUT="$(mkdir -p "$2" && cd "$2" && pwd)"
WORK="$(mkdir -p "$3" && cd "$3" && pwd)"
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$(cd "$HERE/../../.." && pwd)"
VDIR="$SRC/rsr_modes/sim/vectors_modes"
RTL="$SRC/rsr_modes/rtl/cordic_rsr_modes.sv"
UNP="$SRC/rsr_modes/rtl/cordic_unprot_modes.sv"
TMR="$SRC/rsr_modes/tmr/cordic_tmr_modes.sv"
VOT="$SRC/rsr_modes/tmr/tmr_voter.sv"
TBH="$HERE/tb_tmr_modes.sv"
TBL="$HERE/tb_unprot_lat.sv"
TBI="$HERE/tb_tmr_inj.sv"
MODES="CR CV LR LV HR HV"
OOR_MODES="CV LV HV"

mkdir -p "$OUT" "$WORK"
cd "$WORK" || exit 1   # keep Vivado journals out of the source tree

XB="$(dirname "$(command -v xvlog)")"
XVLOG="$XB/xvlog"; XELAB="$XB/xelab"; XSIM="$XB/xsim"
"$XVLOG" -version 2>/dev/null | grep -q 'Simulator 2018\.3' || { echo "XVLOG is not v2018.3: $XVLOG" >&2; exit 1; }

compile_dir() {  # $1 = work subdir; compiles all tops once
    local d="$WORK/$1"
    mkdir -p "$d"; cd "$d" || exit 1
    "$XVLOG" -sv -i "$HERE" \
        "$RTL" "$UNP" "$TMR" "$VOT" "$TBH" "$TBL" "$TBI" \
        > xvlog.log 2>&1 || { echo "XVLOG FAIL $1"; return 1; }
    for m in $MODES; do
        "$XELAB" -debug off tb_tmr_modes -generic_top "MODE=$m" -s "tb_$m" \
            > "xelab_tb_$m.log" 2>&1 || { echo "XELAB tb_tmr_modes $m FAIL"; return 1; }
        "$XELAB" -debug off tb_unprot_lat -generic_top "MODE=$m" -s "tb_unp_$m" \
            > "xelab_unp_$m.log" 2>&1 || { echo "XELAB tb_unprot_lat $m FAIL"; return 1; }
        "$XELAB" -debug off tb_tmr_inj -generic_top "MODE=$m" -s "tb_inj_$m" \
            > "xelab_inj_$m.log" 2>&1 || { echo "XELAB tb_tmr_inj $m FAIL"; return 1; }
    done
    cd "$WORK" || exit 1
}

oor_of() { case " $OOR_MODES " in *" $1 "*) echo 1;; *) echo 0;; esac; }

run_health() {
    compile_dir h
    for m in $MODES; do
        d="$WORK/h"; cd "$d" || exit 1
        timeout 1800 "$XSIM" "tb_$m" -R \
            -testplusarg VEC_DIR="$VDIR" -testplusarg NVEC=0 \
            -testplusarg OOR="$(oor_of "$m")" \
            > "$OUT/H1_$m.log" 2>&1
        echo "H1_$m rc=$?" >> "$OUT/timing.tsv"
        timeout 600 "$XSIM" "tb_unp_$m" -R \
            -testplusarg VEC_DIR="$VDIR" -testplusarg NVEC=64 \
            > "$OUT/H2_unp_$m.log" 2>&1
        echo "H2_unp_$m rc=$?" >> "$OUT/timing.tsv"
        cd "$WORK" || exit 1
    done
}

run_inj() {
    compile_dir i
    # inj_table.tsv
    {
        printf 'mode\trow\tclass\tdomain\tboundary\tfield\tbit\tstuck_orig\tstuck_final\tflipped\tn_diff\ttarget\tfv_ok\tfv_bad\tne\tne_eq_ndiff\tnout\textra\tdrain_err\terrs\toutcome\tsupplement\tnote\n'
        for m in $MODES; do
            # rows for this mode from the committed case table
            awk -F'\t' -v M="$m" 'NR>1 && $1==M {print $2"\t"$3"\t"$4"\t"$5"\t"$6"\t"$7"\t"$8"\t"$9"\t"$10"\t"$11"\t"$12}' \
                "$HERE/inj_cases_tmr.tsv" | while IFS=$'\t' read -r row cls dom bnd fld bit so sf fl nd tgt; do
                cd "$WORK/i" || exit 1
                lg="$OUT/inj_${m}_r${row}.log"
                timeout 900 "$XSIM" "tb_inj_$m" -R \
                    -testplusarg VEC_DIR="$VDIR" -testplusarg NVEC=4096 \
                    -testplusarg OOR=0 -testplusarg INJ_ROW="$row" -testplusarg INJ_FB=0 \
                    > "$lg" 2>&1
                rc=$?
                echo "inj_${m}_r${row} rc=$rc" >> "$OUT/timing.tsv"
                # parse verdict line: TB_TMR_INJ MODE=.. ROW=.. fv_ok=.. fv_bad=.. ne=.. errs=..
                vline=$(grep -oE 'TB_TMR_INJ MODE=[A-Z]+ ROW=[0-9]+ fv_ok=[0-9]+ fv_bad=[0-9]+ ne=[0-9]+ errs=[0-9]+' "$lg" | tail -1)
                fv_ok=$(echo "$vline" | grep -oE 'fv_ok=[0-9]+' | cut -d= -f2)
                fv_bad=$(echo "$vline" | grep -oE 'fv_bad=[0-9]+' | cut -d= -f2)
                ne=$(echo "$vline" | grep -oE 'ne=[0-9]+' | cut -d= -f2)
                errs=$(echo "$vline" | grep -oE 'errs=[0-9]+' | cut -d= -f2)
                [ -z "$fv_ok" ] && { fv_ok=-1; fv_bad=-1; ne=-1; errs=-1; }
                # count line: [PASS|FAIL] INJ ... nout=.. extra=.. drain_err=..
                cline=$(grep -E '\[(PASS|FAIL)\] INJ mode=' "$lg" | tail -1)
                nout=$(echo "$cline" | grep -oE 'nout=[0-9]+' | cut -d= -f2)
                extra=$(echo "$cline" | grep -oE 'extra=[0-9]+' | cut -d= -f2)
                drn=$(echo "$cline" | grep -oE 'drain_err=[0-9]+' | cut -d= -f2)
                [ -z "$nout" ] && { nout=-1; extra=-1; drn=-1; }
                if [ "$cls" = "N" ]; then eq=NA
                elif [ "$ne" = "$nd" ]; then eq=yes; else eq=no; fi
                # outcome: count line must be complete (nout=4096, extra=0, drain_err=0)
                # else invalid; N must be WRONG; S/Z/V masked iff fv_bad==0 && ne>0 && errs==0
                if [ "$fv_ok" = "-1" ] || [ "$nout" = "-1" ]; then oc=PARSE_FAIL
                elif [ "$nout" != 4096 ] || [ "$extra" != 0 ] || [ "$drn" != 0 ]; then oc=INVALID_COUNT
                elif [ "$cls" = "N" ]; then
                    oc=$([ "$errs" -gt 0 ] && echo WRONG || echo UNEXPECTED_CLEAN)
                elif [ "$fv_bad" -gt 0 ]; then oc=FORCE_BAD
                elif [ "$ne" -eq 0 ]; then oc=INVISIBLE
                elif [ "$errs" -gt 0 ]; then oc=WRONG
                else oc=masked; fi
                printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
                    "$m" "$row" "$cls" "$dom" "$bnd" "$fld" "$bit" "$so" "$sf" "$fl" "$nd" "$tgt" \
                    "$fv_ok" "$fv_bad" "$ne" "$eq" "$nout" "$extra" "$drn" "$errs" "$oc" "0" "$([ "$fl" = 1 ] && echo '卡住值已取反' || echo '')"
            done
        done
    } > "$OUT/inj_table.tsv"
}

case "$SEG" in
    health) run_health ;;
    inj)    run_inj ;;
    lat)    compile_dir hlat; cd "$WORK/hlat" || exit 1
            for m in $MODES; do
                timeout 600 "$XSIM" "tb_unp_$m" -R \
                    -testplusarg VEC_DIR="$VDIR" -testplusarg NVEC=64 \
                    > "$OUT/H2_unp_$m.log" 2>&1
                echo "H2_unp_$m rc=$?" >> "$OUT/timing.tsv"
            done ;;
    all)    run_health; run_inj ;;
    *) echo "usage: $0 <health|inj|lat|all> <out_dir> <work_root>" >&2; exit 2 ;;
esac
echo "RUN_TMR_${SEG}_DONE out=$OUT"

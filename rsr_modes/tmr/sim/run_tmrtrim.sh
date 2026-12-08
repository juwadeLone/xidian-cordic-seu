#!/bin/bash
# run_tmrtrim.sh -- sim campaign for task 20261206-lab-rsr-modes-tmrtrim (card 3.2/3.3)
#   bash rsr_modes/tmr/sim/run_tmrtrim.sh <health|injT|injZ> <out_dir> <work_root>
#
#   health : H1T (TRIM=1 full vectors + OOR) -> H1T_<MODE>.log,
#            H1Z (TRIM=0 full vectors + OOR) -> H1Z_<MODE>.log.
#            H2T: lat evidence is the lat=<n> field of the H1T verdict lines.
#   injT   : TRIM=1 injection: original rows (minus n/a-trimmed) + supplementary
#            rows from inj_cases_tmrtrim.tsv / inj_cases_trim_suppl.tsv
#            -> injT_<MODE>_r<row>.log, inj_table_trim.tsv.
#   injZ   : TRIM=0 injection rerun with the reworked case table
#            -> injZ_<MODE>_r<row>.log, inj_table_zero.tsv (byte-compare vs R).
#
# Vivado 2018.3 must be on PATH; this script checks the xvlog version.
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
TBI="$HERE/tb_tmr_inj.sv"
MODES="CR CV LR LV HR HV"
OOR_MODES="CV LV HV"

mkdir -p "$OUT" "$WORK"
cd "$WORK" || exit 1

XB="$(dirname "$(command -v xvlog)")"
XVLOG="$XB/xvlog"; XELAB="$XB/xelab"; XSIM="$XB/xsim"
"$XVLOG" -version 2>/dev/null | grep -q 'Simulator 2018\.3' || { echo "XVLOG is not v2018.3: $XVLOG" >&2; exit 1; }

compile_dir() {  # $1 = work subdir, $2 = TRIM
    local d="$WORK/$1"
    mkdir -p "$d"; cd "$d" || exit 1
    "$XVLOG" -sv -i "$HERE" -i "$SRC/rsr_modes/tmr" \
        "$RTL" "$UNP" "$TMR" "$VOT" "$TBH" "$TBI" \
        > xvlog.log 2>&1 || { echo "XVLOG FAIL $1"; return 1; }
    for m in $MODES; do
        "$XELAB" -debug off tb_tmr_modes -generic_top "MODE=$m" -generic_top "TRIM=$2" -s "tb_${m}_t$2" \
            > "xelab_tb_${m}_t$2.log" 2>&1 || { echo "XELAB tb_tmr_modes $m t$2 FAIL"; return 1; }
        "$XELAB" -debug off tb_tmr_inj -generic_top "MODE=$m" -generic_top "TRIM=$2" -s "tb_inj_${m}_t$2" \
            > "xelab_inj_${m}_t$2.log" 2>&1 || { echo "XELAB tb_tmr_inj $m t$2 FAIL"; return 1; }
    done
    cd "$WORK" || exit 1
}

oor_of() { case " $OOR_MODES " in *" $1 "*) echo 1;; *) echo 0;; esac; }

run_health() {
    compile_dir ht 1
    compile_dir hz 0
    for m in $MODES; do
        cd "$WORK/ht" || exit 1
        timeout 1800 "$XSIM" "tb_${m}_t1" -R \
            -testplusarg VEC_DIR="$VDIR" -testplusarg NVEC=0 \
            -testplusarg OOR="$(oor_of "$m")" \
            > "$OUT/H1T_$m.log" 2>&1
        echo "H1T_$m rc=$?" >> "$OUT/timing.tsv"
        cd "$WORK/hz" || exit 1
        timeout 1800 "$XSIM" "tb_${m}_t0" -R \
            -testplusarg VEC_DIR="$VDIR" -testplusarg NVEC=0 \
            -testplusarg OOR="$(oor_of "$m")" \
            > "$OUT/H1Z_$m.log" 2>&1
        echo "H1Z_$m rc=$?" >> "$OUT/timing.tsv"
        cd "$WORK" || exit 1
    done
}

# run one injection row; echoes one inj_table line (23 cols, R layout; injT
# inserts compressed-position column after target -> 24 cols)
#   $1=TRIM $2=mode $3..$14 row cls dom bnd fld bit so sf fl nd tgt suppl
sim_row() {
    local tr="$1" m="$2" row="$3" cls="$4" dom="$5" bnd="$6" fld="$7" bit="$8"
    local so="$9" sf="${10}" fl="${11}" nd="${12}" tgt="${13}" suppl="${14}"
    cd "$WORK/i$tr" || exit 1
    lg="$OUT/${tag}_${m}_r${row}.log"
    timeout 900 "$XSIM" "tb_inj_${m}_t$tr" -R \
        -testplusarg VEC_DIR="$VDIR" -testplusarg NVEC=4096 \
        -testplusarg OOR=0 -testplusarg INJ_ROW="$row" -testplusarg INJ_FB=0 \
        > "$lg" 2>&1
    rc=$?
    echo "${tag}_${m}_r${row} rc=$rc" >> "$OUT/timing.tsv"
    vline=$(grep -oE 'TB_TMR_INJ MODE=[A-Z]+ ROW=[-0-9]+ fv_ok=[0-9]+ fv_bad=[0-9]+ ne=[0-9]+ errs=[0-9]+' "$lg" | tail -1)
    fv_ok=$(echo "$vline" | grep -oE 'fv_ok=[0-9]+' | cut -d= -f2)
    fv_bad=$(echo "$vline" | grep -oE 'fv_bad=[0-9]+' | cut -d= -f2)
    ne=$(echo "$vline" | grep -oE 'ne=[0-9]+' | cut -d= -f2)
    errs=$(echo "$vline" | grep -oE 'errs=[0-9]+' | cut -d= -f2)
    [ -z "$fv_ok" ] && { fv_ok=-1; fv_bad=-1; ne=-1; errs=-1; }
    cline=$(grep -E '\[(PASS|FAIL)\] INJ mode=' "$lg" | tail -1)
    nout=$(echo "$cline" | grep -oE 'nout=[0-9]+' | cut -d= -f2)
    extra=$(echo "$cline" | grep -oE 'extra=[0-9]+' | cut -d= -f2)
    drn=$(echo "$cline" | grep -oE 'drain_err=[0-9]+' | cut -d= -f2)
    [ -z "$nout" ] && { nout=-1; extra=-1; drn=-1; }
    if [ "$cls" = "N" ]; then eq=NA
    elif [ "$ne" = "$nd" ]; then eq=yes; else eq=no; fi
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
        "$fv_ok" "$fv_bad" "$ne" "$eq" "$nout" "$extra" "$drn" "$errs" "$oc" "$suppl" \
        "$([ "$fl" = 1 ] && echo '卡住值已取反' || echo '')"
}

# injection runner: $1 = TRIM (0/1), $2 = out tag, $3 = inj_table name
run_inj() {
    local tr="$1" tag="$2" itab="$3"
    rm -f "$OUT"/inj_table_trim_suppl.tsv.frag.* 2>/dev/null
    compile_dir "i$tr" "$tr"
    {
        if [ "$tr" = 1 ]; then
            printf 'mode\trow\tclass\tdomain\tboundary\tfield\tbit\tstuck_orig\tstuck_final\tflipped\tn_diff\ttarget\tpos\tfv_ok\tfv_bad\tne\tne_eq_ndiff\tnout\textra\tdrain_err\terrs\toutcome\tsupplement\tnote\n'
        else
            printf 'mode\trow\tclass\tdomain\tboundary\tfield\tbit\tstuck_orig\tstuck_final\tflipped\tn_diff\ttarget\tfv_ok\tfv_bad\tne\tne_eq_ndiff\tnout\textra\tdrain_err\terrs\toutcome\tsupplement\tnote\n'
        fi
        for m in $MODES; do
            if [ "$tr" = 0 ]; then
                # inj_cases_tmr.tsv: mode row class domain boundary field bit
                # stuck_orig stuck_final flipped n_diff target note (13 cols)
                awk -F'\t' -v M="$m" -v SUP=0 'NR>1 && $1==M {print $2"\t"$3"\t"$4"\t"$5"\t"$6"\t"$7"\t"$8"\t"$9"\t"$10"\t"$11"\t"$12"\t"SUP"\t"$13}' \
                    "$HERE/inj_cases_tmr.tsv" | while IFS=$'\t' read -r row cls dom bnd fld bit so sf fl nd tgt suppl note; do
                    sim_row "$tr" "$m" "$row" "$cls" "$dom" "$bnd" "$fld" "$bit" "$so" "$sf" "$fl" "$nd" "$tgt" "$suppl"
                done
            else
                # inj_cases_tmrtrim.tsv (16 cols; pos=$13 trim_status=$14 suppl=$15 note=$16)
                awk -F'\t' -v M="$m" 'NR>1 && $1==M {print $2"\t"$3"\t"$4"\t"$5"\t"$6"\t"$7"\t"$8"\t"$9"\t"$10"\t"$11"\t"$12"\t"$13"\t"$14"\t"$15"\t"$16}' \
                    "$HERE/inj_cases_tmrtrim.tsv" | while IFS=$'\t' read -r row cls dom bnd fld bit so sf fl nd tgt pos tstat suppl note; do
                    if [ "$tstat" != "keep" ] && [ "$cls" != "N" ]; then
                        if [ "$cls" = "S" ]; then
                            # card 3.3: S rows on trimmed bits are still injected
                            # (register bit exists, unread); outcome must be masked,
                            # recorded as `trimmed`; ne recorded but not checked.
                            line=$(sim_row "$tr" "$m" "$row" "$cls" "$dom" "$bnd" "$fld" "$bit" "$so" "$sf" "$fl" "$nd" "$tgt" "$suppl")
                            printf '%s\n' "$line" | awk -F'\t' -v P="$pos" '{printf "%s", $1; for (i=2;i<=12;i++) printf "\t%s", $i; printf "\t%s", P; for (i=13;i<=16;i++) printf "\t%s", $i; printf "\t-"; for (i=18;i<=20;i++) printf "\t%s", $i; printf "\t%s", ($21=="masked" ? "trimmed" : $21); for (i=22;i<=NF;i++) printf "\t%s", $i; printf "\n"}'
                        else
                            # Z/V rows on trimmed bits: port/register bit does not
                            # exist under TRIM=1; not run, outcome n/a-trimmed.
                            printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t-\t-\t-\t-\t-\t-\t-\t-\tn/a-trimmed\t%s\t%s\n' \
                                "$m" "$row" "$cls" "$dom" "$bnd" "$fld" "$bit" "$so" "$sf" "$fl" "$nd" "$tgt" "$pos" "$suppl" "$note"
                        fi
                    else
                        line=$(sim_row "$tr" "$m" "$row" "$cls" "$dom" "$bnd" "$fld" "$bit" "$so" "$sf" "$fl" "$nd" "$tgt" "$suppl")
                        # insert pos column after target (field 12)
                        printf '%s\n' "$line" | awk -F'\t' -v P="$pos" '{printf "%s", $1; for (i=2;i<=12;i++) printf "\t%s", $i; printf "\t%s", P; for (i=13;i<=NF;i++) printf "\t%s", $i; printf "\n"}'
                    fi
                done
                # supplementary rows (separate table; inj_cases_trim_suppl.tsv):
                # mode row src_row class domain boundary field bit pos stuck_orig stuck_final flipped n_diff source note
                awk -F'\t' -v M="$m" 'NR>1 && $1==M {print $2"\t"$3"\t"$4"\t"$5"\t"$6"\t"$7"\t"$8"\t"$9"\t"$10"\t"$11"\t"$12"\t"$13"\t"$14"\t"$15}' \
                    "$HERE/inj_cases_trim_suppl.tsv" | while IFS=$'\t' read -r row src cls dom bnd fld bit pos so sf fl nd source note; do
                    line=$(sim_row "$tr" "$m" "$row" "$cls" "$dom" "$bnd" "$fld" "$bit" "$so" "$sf" "$fl" "$nd" "r0.$fld" "$src")
                    # sim_row fields: 1 mode 2 row 3 cls 4 dom 5 bnd 6 fld 7 bit 8 so 9 sf
                    # 10 fl 11 nd 12 tgt 13 fv_ok 14 fv_bad 15 ne 16 eq 17 nout 18 extra
                    # 19 drn 20 errs 21 oc 22 suppl(=src_row) 23 note
                    # suppl table: insert pos after target, move src_row next to row,
                    # append source before note.
                    printf '%s\n' "$line" | awk -F'\t' -v P="$pos" -v SRC="$source" '{
                        printf "%s\t%s\t%s", $1, $2, $22
                        for (i=3;i<=12;i++) printf "\t%s", $i
                        printf "\t%s", P
                        for (i=13;i<=21;i++) printf "\t%s", $i
                        printf "\t%s\t%s\n", SRC, $23
                    }' >> "$OUT/inj_table_trim_suppl.tsv.frag.$m"
                done
            fi
        done
    } > "$OUT/$itab"
    if [ "$tr" = 1 ]; then
        {
            printf 'mode\trow\tsrc_row\tclass\tdomain\tboundary\tfield\tbit\tstuck_orig\tstuck_final\tflipped\tn_diff\ttarget\tpos\tfv_ok\tfv_bad\tne\tne_eq_ndiff\tnout\textra\tdrain_err\terrs\toutcome\tsource\tnote\n'
            for m in $MODES; do
                [ -f "$OUT/inj_table_trim_suppl.tsv.frag.$m" ] && cat "$OUT/inj_table_trim_suppl.tsv.frag.$m"
                rm -f "$OUT/inj_table_trim_suppl.tsv.frag.$m"
            done
        } > "$OUT/inj_table_trim_suppl.tsv"
    fi
}

run_injT() { run_inj 1 injT inj_table_trim.tsv; }
run_injZ() { run_inj 0 injZ inj_table_zero.tsv; }

case "$SEG" in
    health) run_health ;;
    injT)   run_injT ;;
    injZ)   run_injZ ;;
    all)    run_health; run_injT; run_injZ ;;
    *) echo "usage: $0 <health|injT|injZ|all> <out_dir> <work_root>" >&2; exit 2 ;;
esac
echo "RUN_TMRTRIM_${SEG}_DONE out=$OUT"

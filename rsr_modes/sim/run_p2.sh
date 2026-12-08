#!/bin/bash
# P2 six-mode RSR smoke/full runner (TASK.md 20261205-lab-rsr-modes section 2.3/3.3/4.1).
#   bash rsr_modes/sim/run_p2.sh <A|B> <result_dir> <xsim_work_dir>
# Compiles and runs every xsim of the segment; xvlog/xelab/xsim logs are copied
# verbatim into <result_dir>.  Last stdout line (also printed on mid-run stops
# via `trap write_final EXIT`):
#   "P2<SEG>_SUMMARY items_pass=<n> items_fail=<n> runs=<n> run_fail=<n>[ stopped_at=<where>]".
# Environment: XILINX_BIN (default /tools/Xilinx/Vivado/2018.3/bin), PY (default python3).
set -u
REPO=$(cd "$(dirname "$0")/../.." && pwd)
SEG=$1
OUT=$2
WORK=$3
case "$SEG" in A|B) ;; *) echo "usage: run_p2.sh <A|B> <result_dir> <work_dir>"; exit 2;; esac
mkdir -p "$OUT" "$WORK"
OUT=$(cd "$OUT" && pwd)
WORK=$(cd "$WORK" && pwd)

case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) XB=${XILINX_BIN:-C:/Xilinx/Vivado/2018.3/bin}; EXT=.bat; PY=${PY:-python} ;;
    *)                    XB=${XILINX_BIN:-/tools/Xilinx/Vivado/2018.3/bin}; EXT=;    PY=${PY:-python3} ;;
esac
# TASK.md 2.3: source the Vivado environment before running xsim/xvlog/xelab.
if [ "$EXT" = "" ] && [ -f /tools/Xilinx/Vivado/2018.3/settings64.sh ]; then
    . /tools/Xilinx/Vivado/2018.3/settings64.sh >/dev/null 2>&1 || true
fi
RTL=$REPO/rsr_modes/rtl
SIM=$REPO/rsr_modes/sim
VDIR=$SIM/vectors_modes
V4DIR=$REPO/rsr_v4p/sim/vectors_v2
MODES="CR CV LR LV HR HV"
VEC_MODES="CV LV HV"   # modes with OOR vector sets
STOP_MODES="CR CV LR LV HR HV"   # B-segment items that trigger [STOP] on failure

cd "$WORK" || exit 1   # before any xvlog/xelab probe: they drop *.log stubs in cwd

# environment.txt (TASK.md 3.1)
{
    echo "date_utc: $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    uname -a
    echo "nproc: $(nproc)"
    "$XB/xvlog$EXT" --version 2>&1 | head -3
    "$XB/xelab$EXT" -version 2>&1 | head -3 || true
    "$PY" --version 2>&1
    "$PY" -c 'import numpy; print("numpy", numpy.__version__)' 2>&1 || echo "numpy: not installed"
    echo "XILINX_BIN=$XB"
    echo "git_head: $(git -C "$REPO" rev-parse HEAD)"
    echo "git_status_short:"
    gs=$(git -C "$REPO" status --short)
    if [ -z "$gs" ]; then echo "<empty>"; else printf '%s\n' "$gs"; fi
} > "$OUT/environment.txt" 2>&1

RUNS=0; RUN_FAIL=0; ITEMS_PASS=0; ITEMS_FAIL=0
TIMING=$OUT/timing.tsv
: > "$TIMING"
STOPPED_AT=""
FINAL_DONE=""

count_items() {
    ITEMS_PASS=0; ITEMS_FAIL=0
    local f np nf
    for f in "$OUT"/*.log; do
        [ -e "$f" ] || continue
        np=$(grep -c '\[PASS\]' "$f" 2>/dev/null); np=${np:-0}
        nf=$(grep -c '\[FAIL\]' "$f" 2>/dev/null); nf=${nf:-0}
        ITEMS_PASS=$((ITEMS_PASS + np))
        ITEMS_FAIL=$((ITEMS_FAIL + nf))
    done
}

# Always-on exit report (trap write_final EXIT): appends git_status_after to
# environment.txt, writes summary_counts.txt, regenerates B_timeouts.tsv after
# a clean A segment, and prints the P2<SEG>_SUMMARY line exactly once -- also
# on mid-run [STOP] / compile / timeout exits.
write_final() {
    [ -n "$FINAL_DONE" ] && return 0
    FINAL_DONE=1
    {
        echo "git_status_after:"
        gs=$(git -C "$REPO" status --short)
        if [ -z "$gs" ]; then echo "<empty>"; else printf '%s\n' "$gs"; fi
    } >> "$OUT/environment.txt"
    count_items
    {
        for f in "$OUT"/*.log; do
            [ -e "$f" ] || continue
            grep -oE '\[PASS\]|\[FAIL\]|TB_[A-Z_0-9]+ (PASS|FAIL)|A3N_SELF_PROOF (PASS|FAIL)' "$f" 2>/dev/null \
                | sed "s|^|$(basename "$f"): |"
        done | sort
    } > "$OUT/summary_counts.txt"
    if [ "$SEG" = "A" ] && [ -z "$STOPPED_AT" ] && [ -s "$TIMING" ]; then
        "$PY" -I -B "$SIM/gen_b_timeouts.py" "$TIMING" "$OUT/B_timeouts.tsv" || true
    fi
    echo "P2${SEG}_SUMMARY items_pass=$ITEMS_PASS items_fail=$ITEMS_FAIL runs=$RUNS run_fail=$RUN_FAIL${STOPPED_AT:+ stopped_at=$STOPPED_AT}"
    return 0
}
trap write_final EXIT

# run_xsim <snapshot> <logname> <stop_on_fail> <timeout_s> [plusargs...]
#   stop_on_fail=1: a failed run prints "[STOP] stop condition triggered on <name>"
#                   and exits 1 immediately (all A items; B1, B2-CR, B3, B3n, B4, B5, B6).
#   stop_on_fail=0: the run is only counted (B2 non-CR F-item diffs are recorded,
#                   not judged; B7/B8 record outcomes).  Still fails the run -- and
#                   the script at the end -- if xsim exits nonzero or the closing
#                   verdict line is missing/duplicated.
#   timeout_s>0 wraps xsim in `timeout`; rc==124 prints "[STOP] timeout 10x
#   exceeded" and exits 1 (B-segment 10x upper bound per item).
# A run passes only if rc==0 AND exactly one closing verdict line
#   ^(TB_RSR_MODES|TB_UNPROT_MODES|TB_CR_EQUIV) .*(PASS|FAIL)
# exists AND (stop_on_fail=0 OR it contains PASS and no "[FAIL]" item line).
run_xsim() {
    local snap=$1 name=$2 stopfail=$3 tmo=$4; shift 4
    local t0 t1 rc verdict ok
    t0=$(date +%s)
    RUNS=$((RUNS + 1))
    if [ "$tmo" -gt 0 ]; then
        timeout "$tmo" "$XB/xsim$EXT" "$snap" -R "$@" > "$OUT/$name.log" 2>&1
    else
        "$XB/xsim$EXT" "$snap" -R "$@" > "$OUT/$name.log" 2>&1
    fi
    rc=$?
    t1=$(date +%s)
    printf '%s\t%s\t%s\n' "$name" "$((t1-t0))" "$rc" >> "$TIMING"
    grep -E '\[PASS\]|\[FAIL\]|\[ROW\]|\[DONE\]|TB_|SELF_PROOF|EQUIV_MIS' "$OUT/$name.log" | sed 's/^/  /'
    if [ "$rc" -eq 124 ]; then
        echo "[STOP] timeout 10x exceeded ($name)"
        STOPPED_AT="$name"
        exit 1
    fi
    verdict=$(grep -cE '^(TB_RSR_MODES|TB_UNPROT_MODES|TB_CR_EQUIV) .*(PASS|FAIL)' "$OUT/$name.log")
    ok=1
    if [ "$rc" -ne 0 ] || [ "$verdict" -ne 1 ]; then ok=0; fi
    if [ "$stopfail" -eq 1 ]; then
        if ! grep -qE '^(TB_RSR_MODES|TB_UNPROT_MODES|TB_CR_EQUIV) .*PASS' "$OUT/$name.log"; then ok=0; fi
        if grep -q '\[FAIL\]' "$OUT/$name.log"; then ok=0; fi
    fi
    if [ "$ok" -eq 0 ]; then
        RUN_FAIL=$((RUN_FAIL + 1))
        if [ "$stopfail" -eq 1 ]; then
            echo "[STOP] stop condition triggered on $name"
            STOPPED_AT="$name"
            exit 1
        fi
    fi
    return 0
}

# ---------- compile ----------
"$XB/xvlog$EXT" -sv -i "$SIM" \
    "$RTL/cordic_rsr_modes.sv" "$RTL/cordic_unprot_modes.sv" \
    "$SIM/tb_rsr_modes.sv" "$SIM/tb_unprot_modes.sv" "$SIM/tb_cr_equiv.sv" \
    > "$OUT/xvlog.out" 2>&1 || { tail -30 "$OUT/xvlog.out"; STOPPED_AT="compile"; exit 1; }
"$XB/xvlog$EXT" -sv -work v4lib "$REPO/rsr_v4p/rtl/cordic_sin_rsr_v4p_v4.sv" \
    > "$OUT/xvlog_v4.out" 2>&1 || { tail -30 "$OUT/xvlog_v4.out"; STOPPED_AT="compile"; exit 1; }
cp "$OUT/xvlog.out" "$WORK/xvlog.out"; cp "$OUT/xvlog_v4.out" "$WORK/xvlog_v4.out"

oor_of() { case " $VEC_MODES " in *" $1 "*) echo 1;; *) echo 0;; esac; }

# A0/B-shared elaboration: every mode of tb_rsr_modes + tb_unprot_modes + equiv
for m in $MODES; do
    "$XB/xelab$EXT" -debug off tb_rsr_modes -generic_top "MODE=$m" -s "tb_$m" \
        > "$OUT/xelab_tb_$m.log" 2>&1 || { tail -20 "$OUT/xelab_tb_$m.log"; STOPPED_AT="compile"; exit 1; }
    cp "$OUT/xelab_tb_$m.log" "$WORK/xelab_tb_$m.log"
    "$XB/xelab$EXT" -debug off tb_unprot_modes -generic_top "MODE=$m" -s "tb_unp_$m" \
        > "$OUT/xelab_unp_$m.log" 2>&1 || { tail -20 "$OUT/xelab_unp_$m.log"; STOPPED_AT="compile"; exit 1; }
    cp "$OUT/xelab_unp_$m.log" "$WORK/xelab_unp_$m.log"
done
"$XB/xelab$EXT" -debug off -L v4lib tb_cr_equiv -s tb_equiv \
    > "$OUT/xelab_equiv.log" 2>&1 || { tail -30 "$OUT/xelab_equiv.log"; STOPPED_AT="compile"; exit 1; }
cp "$OUT/xelab_equiv.log" "$WORK/xelab_equiv.log"

# module source list (TASK.md 2.3): every compiled module and its library
{
    echo "# module sources from xelab_equiv.log 'Compiling module' lines"
    grep 'Compiling module' "$OUT/xelab_equiv.log" | sed 's/^/  /'
    echo "# file attribution:"
    echo "  work.cordic_rsr_modes*      <- rsr_modes/rtl/cordic_rsr_modes.sv"
    echo "  work.cordic_unprot_modes*   <- rsr_modes/rtl/cordic_unprot_modes.sv (not in equiv snapshot)"
    echo "  work.tb_cr_equiv            <- rsr_modes/sim/tb_cr_equiv.sv"
    echo "  v4lib.*                     <- rsr_v4p/rtl/cordic_sin_rsr_v4p_v4.sv"
} > "$OUT/module_sources.txt"

# ---------- A segment ----------
if [ "$SEG" = A ]; then
    echo "=== A0: xelab all modes (done above; see xelab_tb_*.log) ==="

    echo "=== A1: CR clean scenarios vs model ==="
    run_xsim tb_CR A1_CR_clean 1 0 -testplusarg PART_CLEAN=1 -testplusarg VEC_DIR="$VDIR"

    echo "=== A2: CR F1-F23 ==="
    run_xsim tb_CR A2_CR_F1_F23 1 0 -testplusarg PART_FAULT=1 -testplusarg VEC_DIR="$VDIR"

    echo "=== A3: tb_cr_equiv scenarios + 20000 random ==="
    run_xsim tb_equiv A3_equiv 1 0 -testplusarg NRAND=20000 -testplusarg SEED=20261205 -testplusarg VEC_DIR="$V4DIR"

    echo "=== A3n: tb_cr_equiv self-proof ==="
    run_xsim tb_equiv A3n_equiv_selftest 1 0 -testplusarg FAULT_CYC=2000 -testplusarg NRAND=20000 -testplusarg SEED=20261205 -testplusarg VEC_DIR="$V4DIR"

    for m in CV LR LV HR HV; do
        echo "=== A4: $m clean_roving ==="
        run_xsim "tb_$m" "A4_${m}_clean_roving" 1 0 -testplusarg PART_CLEAN=1 -testplusarg SCEN=clean_roving -testplusarg VEC_DIR="$VDIR"
    done

    for m in $MODES; do
        o=$(oor_of $m)
        echo "=== A5: $m static masks ==="
        run_xsim "tb_$m" "A5_${m}_static" 1 0 -testplusarg PART_HEALTH=1 -testplusarg HMODE=static \
            -testplusarg HMASK_FILE="$SIM/health_masks_a.txt" -testplusarg HNVEC=4096 \
            -testplusarg HOOR=$o -testplusarg VEC_DIR="$VDIR"
        echo "=== A5a: $m roving masks ==="
        run_xsim "tb_$m" "A5a_${m}_roving" 1 0 -testplusarg PART_HEALTH=1 -testplusarg HMODE=roving \
            -testplusarg HMASK_FILE="$SIM/health_masks_a.txt" -testplusarg HNVEC=4096 \
            -testplusarg HOOR=$o -testplusarg VEC_DIR="$VDIR"
        echo "=== A6: $m unprotected REF[12] ==="
        run_xsim "tb_unp_$m" "A6_${m}_unprot" 1 0 -testplusarg NVEC=4096 -testplusarg OOR=$o -testplusarg VEC_DIR="$VDIR"
        echo "=== A7: $m stuck cases ==="
        run_xsim "tb_$m" "A7_${m}_stuck" 1 0 -testplusarg PART_STUCK=1 \
            -testplusarg STUCK_FILE="$SIM/stuck_$m.txt" -testplusarg VEC_DIR="$VDIR" \
            -testplusarg HOOR=$o
    done

    for m in CV LR LV HV; do
        o=$(oor_of $m)
        echo "=== A5b: $m static mask 0 all vectors ==="
        run_xsim "tb_$m" "A5b_${m}_static_all" 1 0 -testplusarg PART_HEALTH=1 -testplusarg HMODE=static \
            -testplusarg HMASK_FILE="$SIM/health_masks_zero.txt" -testplusarg HNVEC=0 \
            -testplusarg HOOR=$o -testplusarg VEC_DIR="$VDIR"
        echo "=== A7b: $m stuck cases rerun ==="
        run_xsim "tb_$m" "A7b_${m}_stuck" 1 0 -testplusarg PART_STUCK=1 \
            -testplusarg STUCK_FILE="$SIM/stuck_$m.txt" -testplusarg HOOR=$o -testplusarg VEC_DIR="$VDIR"
    done
fi

# ---------- B segment ----------
if [ "$SEG" = B ]; then
    # Per-run timeout_s values from B_timeouts.tsv (written by gen_b_timeouts.py
    # at the end of segment A; override the location with B_TIMEOUTS_FILE).
    B_TSV="${B_TIMEOUTS_FILE:-$REPO/campaigns/20261205-lab-rsr-modes/results/P2A_r3/B_timeouts.tsv}"
    [ -f "$B_TSV" ] || B_TSV="$OUT/../P2A_r3/B_timeouts.tsv"
    declare -A B_TMO=()
    if [ -f "$B_TSV" ]; then
        while IFS=$'\t' read -r br aref ats wr es ts; do
            [ -n "$br" ] && [ "$br" != "b_run" ] && B_TMO["$br"]="$ts"
        done < "$B_TSV"
    fi
    check_b_tmo() {
        if [ -z "${B_TMO[$1]:-}" ]; then
            echo "[STOP] missing timeout for $1 in B_timeouts.tsv"
            STOPPED_AT="$1"
            exit 1
        fi
    }
    for m in $MODES; do check_b_tmo "B1_${m}_clean"; check_b_tmo "B2_${m}_F1_F23"; done
    check_b_tmo B3_equiv; check_b_tmo B3n_equiv_selftest
    for m in $MODES; do
        check_b_tmo "B4_${m}_static"; check_b_tmo "B5_${m}_roving"
        check_b_tmo "B6_${m}_unprot"; check_b_tmo "B78_${m}_stuck"
    done
    echo "B_timeouts: $B_TSV ($(wc -l < "$B_TSV" 2>/dev/null || echo 0) lines)"

    echo "=== B1: all modes clean scenarios ==="
    for m in $MODES; do
        run_xsim "tb_$m" "B1_${m}_clean" 1 "${B_TMO[B1_${m}_clean]}" -testplusarg PART_CLEAN=1 -testplusarg VEC_DIR="$VDIR"
    done
    echo "=== B2: all modes F1-F23 ==="
    for m in $MODES; do
        sf=0; if [ "$m" = "CR" ]; then sf=1; fi
        run_xsim "tb_$m" "B2_${m}_F1_F23" $sf "${B_TMO[B2_${m}_F1_F23]}" -testplusarg PART_FAULT=1 -testplusarg VEC_DIR="$VDIR"
    done
    echo "=== B3: tb_cr_equiv 200000 random + self-proof ==="
    run_xsim tb_equiv B3_equiv 1 "${B_TMO[B3_equiv]}" -testplusarg NRAND=200000 -testplusarg SEED=20261205 -testplusarg VEC_DIR="$V4DIR"
    run_xsim tb_equiv B3n_equiv_selftest 1 "${B_TMO[B3n_equiv_selftest]}" -testplusarg FAULT_CYC=2000 -testplusarg NRAND=200000 -testplusarg SEED=20261205 -testplusarg VEC_DIR="$V4DIR"
    for m in $MODES; do
        o=$(oor_of $m)
        echo "=== B4: $m static 92 masks ==="
        run_xsim "tb_$m" "B4_${m}_static" 1 "${B_TMO[B4_${m}_static]}" -testplusarg PART_HEALTH=1 -testplusarg HMODE=static \
            -testplusarg HMASK_FILE="$SIM/health_masks_b.txt" -testplusarg HNVEC=0 \
            -testplusarg HOOR=$o -testplusarg VEC_DIR="$VDIR"
        echo "=== B5: $m roving 7 masks ==="
        run_xsim "tb_$m" "B5_${m}_roving" 1 "${B_TMO[B5_${m}_roving]}" -testplusarg PART_HEALTH=1 -testplusarg HMODE=roving \
            -testplusarg HMASK_FILE="$SIM/health_masks_rov.txt" -testplusarg HNVEC=0 \
            -testplusarg HOOR=$o -testplusarg VEC_DIR="$VDIR"
        echo "=== B6: $m unprotected all vectors ==="
        run_xsim "tb_unp_$m" "B6_${m}_unprot" 1 "${B_TMO[B6_${m}_unprot]}" -testplusarg NVEC=0 -testplusarg OOR=$o -testplusarg VEC_DIR="$VDIR"
        echo "=== B7/B8: $m R0+C stuck cases ==="
        run_xsim "tb_$m" "B78_${m}_stuck" 0 "${B_TMO[B78_${m}_stuck]}" -testplusarg PART_STUCK=1 \
            -testplusarg STUCK_FILE="$SIM/stuck_b_$m.txt" -testplusarg VEC_DIR="$VDIR" \
            -testplusarg HOOR=$o
    done
fi

# ---------- summary ----------
count_items
if [ "$RUN_FAIL" -gt 0 ]; then exit 1; fi
if [ "$SEG" = "A" ] && [ "$ITEMS_FAIL" -gt 0 ]; then exit 1; fi

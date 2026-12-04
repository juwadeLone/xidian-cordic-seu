#!/bin/bash
# Task 20261126-tc-b: Tc2-D phase B, pairs of two faults injected one after the other without repair
# (multi-fault scheme v0 sections 5 and 6 and revision 2, as adapted for Tc2-D).  Bitstream: Tc2-D rounding-fixed
# build, USR_ACCESS c5e90007.  Pairs: pairs/phase_b_pairs.tsv (800 pairs, 7 cells, frozen before injection).
#   part B1 = runs 1..35 (pilot), part B2 = runs 36..800; each part is dispatched on its own.
#
#   bash run_tc_b.sh <repo = worktree at the task commit> <results dir> <work dir> <B1|B2>
#
# One host/inject_tmr.py invocation per pair = one two-shot cumulative experiment (no code change):
#   health pre (golden, TMR_STAT flags 0) -> SEM I, N <first> -> RUN 1, read-back, TMR_STAT
#   -> SEM I, N <second> (first still in) -> RUN 2, read-back, TMR_STAT
#   -> SEM I, N <second>, I, N <first> (reverse order, flips both back) -> S, O (no essential-bit error)
#   -> health post (golden, flags 0).
# rc 0 and class OK = the pair is judged later from its record (OK / FAIL); a repair SEM report other than
# the plain "O SC 02 O>" makes it U and the board is reprogrammed before the next pair (D178).
# rc 1 = U: volatile reprogram + JTAG read-back, then the next pair; except class HEALTH_PRE_FAIL, which
# stops the part.  Stop rules in TASK.md section 5.
# Raw records go to <work dir>/raw/exp/<pair>/; <results dir> receives the packed set (step 12).
# NO configuration flash, NO rebuild, no code / parameter / pair / verdict changes, no retries.
#
# Environment (defaults = TASK.md section 2): VIVADO VENV PORT USR FUSE_DNA DNA_PORT BIT SPLIT READ IFACE
# One line per step in <results dir>/steps.log; the last is TC2_<part> DONE ok | FAIL <why>.
#    1 manifest           2 environment          3 bitstream + split identity    4 pairs + guard
#    5 busy check         6 program + read-back  7 health (UART)                 8 health (UDP, READ=udp)
#    9 pairs              10 end: reprogram, read-back, health                  11 ledger
#   12 pack + hygiene
set -u
export LC_ALL=C
REPO=$(cd "$1" && pwd); OUT=$2; WORK=$3; PART=$4
case "$PART" in
    B1) FROM=1;  TO=35 ;;
    B2) FROM=36; TO=800 ;;
    *) echo "part must be B1 or B2"; exit 64 ;;
esac
VIVADO=${VIVADO:-/tools/Xilinx/Vivado/2018.3/bin/vivado}
VENV=${VENV:-$HOME/l/cordic_seu_work/venv}
PORT=${PORT:-/dev/ttyACM0}
USR=${USR:-c5e90007}
FUSE_DNA=${FUSE_DNA:-2A16872204AE1273}
DNA_PORT=${DNA_PORT:-048752044e16854}
BIT=${BIT:-/home/xdu/l/cordic_seu_work/20261126-tc-tc2dr/build/cseu_tc2d_top.bit}
SPLIT=${SPLIT:-/home/xdu/l/cordic_seu_work/20261126-tc-census-r2/split/subclass_bits.tsv.gz}
READ=${READ:-udp}
IFACE=${IFACE:-enp4s0}
BIT_SHA=c3c311cd93b85163b46bb27487c792359ccd497761c55684ba0bf444d5e7217c
SPLIT_SHA=05e932d0978b8b0d7a6c51c5b86e0909c4b2cba03496010b70a0901c7eecf6f2
SPLIT_CONTENT_SHA=588354e4cce3588110c6cf1426ac36e16ef4bd5290feb41173b688fc534f2451
GOLD_RAW=161c0f4179dcf36394adca04fe9cef03f1a8aeca427741d2a25892eab432d773
N_PAIRS=800
N_BITS=957
TASKREL=campaigns/20261126-tc-b/task
PAIRS="$REPO/$TASKREL/pairs/phase_b_pairs.tsv"
ARES="/home/xdu/l/cordic_seu/campaigns/20261126-tc-a/results"
PY="$VENV/bin/python"
case "$READ" in udp) UDPARG=(--udp "$IFACE") ;; uart) UDPARG=() ;; *) echo "READ must be udp or uart"; exit 64 ;; esac
RAW="$WORK/raw"
mkdir -p "$OUT/env" "$OUT/report" "$RAW/exp" "$WORK/archive"
E="$OUT/env"
LOG="$OUT/steps.log"; : > "$LOG"
step() { echo "$(date -u +%FT%TZ) $*" | tee -a "$LOG"; }
finish() { step "TC2_$PART DONE $*"; [ "$1" = ok ] && exit 0 || exit 1; }
programmed() { grep -o 'K7_VOLATILE_PROGRAMMED.*' "$1" | head -1; }

step "start part $PART runs $FROM..$TO; repo $REPO; head $(git -C "$REPO" rev-parse HEAD); read $READ ${UDPARG[*]:-}; port $PORT; usr $USR; bit $BIT; work $WORK"

# 1 manifest of the task (paths relative to the repository root)
( cd "$REPO" && sha256sum -c "$TASKREL/MANIFEST.sha256" ) > "$E/check_manifest.txt" 2>&1
rc=$?
step "1 manifest rc=$rc ($(grep -c ': OK$' "$E/check_manifest.txt") files OK)"
[ $rc -eq 0 ] || finish FAIL "manifest"

# 2 environment
{ "$VIVADO" -version 2>/dev/null | head -2; "$PY" --version;
  "$PY" -c 'import serial; print("pyserial", serial.__version__)';
  uname -a; echo "cores $(nproc)"; df -h "$WORK" | tail -1;
  echo "port $PORT"; ls -l "$PORT" 2>&1;
  echo "read $READ iface $IFACE"; ip -br addr show "$IFACE" 2>&1; } > "$E/environment.txt" 2>&1
step "2 env: $(head -1 "$E/environment.txt") | $("$PY" --version 2>&1) | cores $(nproc)"
head -1 "$E/environment.txt" | grep -q 'v2018.3' || finish FAIL "Vivado is not v2018.3"
# host tests (11, as D4 and phase A); the venv has no pytest -> the system python3
if "$PY" -c 'import pytest' 2>/dev/null; then TPY="$PY"; else TPY=python3; fi
( cd "$REPO" && "$TPY" -m pytest host/tests -q ) > "$E/pytest.txt" 2>&1
rc=$?
step "2 pytest ($TPY) rc=$rc: $(tail -1 "$E/pytest.txt")"
[ $rc -eq 0 ] && tail -1 "$E/pytest.txt" | grep -q '^11 passed' || finish FAIL "host tests"

# 3 bitstream + split identity (no rebuild; a mismatch stops)
B_SHA=$(sha256sum "$BIT" | cut -d' ' -f1)
S_SHA=$(sha256sum "$SPLIT" | cut -d' ' -f1)
C_SHA=$(gzip -dc "$SPLIT" | sha256sum | cut -d' ' -f1)
{ echo "bit $BIT $B_SHA"; echo "split $SPLIT $S_SHA"; echo "split content $C_SHA"; } > "$E/identity.txt"
step "3 bit ${B_SHA:0:16}... split ${S_SHA:0:16}... content ${C_SHA:0:16}..."
{ [ "$B_SHA" = "$BIT_SHA" ] && [ "$S_SHA" = "$SPLIT_SHA" ] && [ "$C_SHA" = "$SPLIT_CONTENT_SHA" ]; } \
    || finish FAIL "bitstream or split sha mismatch (do NOT rebuild; report)"

# 4 pairs: regenerate pool and pair table from the phase A records in this checkout and require byte
#   equality (also checks every frame against the d3 census); then holdout_guard over every bit of the 800 pairs
"$PY" -I "$REPO/analysis/multifault/tc2d_phase_b_pairs.py" \
    --targets "$REPO/campaigns/20261126-tc-a/task/targets/phase_a_targets.tsv" \
    --part "A1=$ARES/A1" --part "A2=$ARES/A2" \
    --census "/home/xdu/l/cordic_seu/campaigns/20261126-tc-census/results/census/census_bits.tsv.gz" \
    --seed 20261126 --check-dir "$REPO/$TASKREL/pairs" > "$E/pairs_check.txt" 2>&1
rc=$?
step "4a pairs rc=$rc: $(tail -1 "$E/pairs_check.txt")"
[ $rc -eq 0 ] && tail -1 "$E/pairs_check.txt" | grep -qx "TC2D_PHASE_B_PAIRS ok pairs $N_PAIRS pool 4992 distinct bits $N_BITS seed 20261126" \
    || finish FAIL "pairs check"
awk -F'\t' 'NR > 1 { print $4; print $5 }' "$PAIRS" | sort -u > "$E/pairs_sem_n.txt"
"$PY" "$REPO/mapping/holdout_guard.py" --split "$SPLIT" --expect-split-sha256 "$SPLIT_SHA" \
    --targets "$E/pairs_sem_n.txt" --repo "$REPO" > "$E/holdout_guard.txt" 2>&1
rc=$?
step "4b holdout_guard rc=$rc: $(tail -1 "$E/holdout_guard.txt")"
[ $rc -eq 0 ] && tail -1 "$E/holdout_guard.txt" | grep -qE "^HOLDOUT_GUARD ok split_sha256 $SPLIT_SHA dev $N_BITS$" \
    || finish FAIL "holdout_guard (every bit must be dev)"

# 5 busy check (same rules as run_tmr_t45.sh step 4 and phase A)
{
    echo "## processes (all matches)"
    pgrep -af 'cram_runner|cram_shot|bare_chain_run|run_.*cram|inject\.py|inject_seq\.py|inject_tmr\.py|lnx64\.o/vivado|hw_server'
    echo "## serial port users"
    for p in /dev/ttyACM* /dev/ttyUSB*; do
        [ -e "$p" ] || continue
        if command -v fuser >/dev/null; then echo "$p: $(fuser "$p" 2>/dev/null)"; else echo "$p: fuser unavailable"; fi
    done
    echo "## hw_server port 3121 connections"
    ss -tn state established '( sport = :3121 or dport = :3121 )' 2>&1
} > "$E/busy_check.txt" 2>&1
WHY=""
grep -E '^[0-9]+ ' "$E/busy_check.txt" | grep -v pgrep \
    | grep -E 'cram_runner|cram_shot|bare_chain_run|run_.*cram|inject\.py|inject_seq\.py|inject_tmr\.py|lnx64\.o/vivado' >/dev/null && WHY="$WHY process;"
grep -E '^/dev/tty[A-Z]+[0-9]+: +[0-9]' "$E/busy_check.txt" >/dev/null && WHY="$WHY serial;"
grep -E 'fuser unavailable' "$E/busy_check.txt" >/dev/null && WHY="$WHY no-fuser;"
sed -n '/^## hw_server port 3121/,$p' "$E/busy_check.txt" | grep -E ':3121' >/dev/null && WHY="$WHY hw_server-client;"
if [ -n "$WHY" ]; then
    step "5 board busy:$WHY -- STOP (see env/busy_check.txt)"
    exit 2
fi
step "5 board free"

# program + read-back; $1 = file prefix; returns 0 only if programmed and all three values match
program_check() {
    ( cd "$WORK" && "$VIVADO" -mode batch -nojournal -nolog \
        -source "$REPO/vivado/program_k7_volatile.tcl" -tclargs "$BIT" ) > "$1.program.txt" 2>&1
    programmed "$1.program.txt" >/dev/null || return 1
    ( cd "$WORK" && "$VIVADO" -mode batch -nojournal -nolog \
        -source "$REPO/campaigns/20261109-lab-board1/task/jtag_probe.tcl" -tclargs "$1.jtag_properties.txt" ) \
        > "$1.jtag_console.txt" 2>&1
    grep -h '^JTAG' "$1.jtag_console.txt" > "$1.jtag_summary.txt"
    local u d f
    u=$(awk '$4 == "REGISTER.USR_ACCESS" { print tolower($5) }' "$1.jtag_summary.txt")
    d=$(awk '$4 == "REGISTER.IR.BIT5_DONE" { print $5 }' "$1.jtag_summary.txt")
    f=$(awk '$4 == "REGISTER.EFUSE.FUSE_DNA" { print $5 }' "$1.jtag_summary.txt")
    echo "usr_access $u done $d fuse_dna $f" > "$1.readback.txt"
    [ "$u" = "$USR" ] && [ "$d" = 1 ] && [ "$f" = "$FUSE_DNA" ]
}

# 6 JTAG volatile programming (never the flash) + read-back
program_check "$E/start"
rc=$?
step "6 program + read-back rc=$rc: $(cat "$E/start.readback.txt" 2>/dev/null)"
[ $rc -eq 0 ] || finish FAIL "programming or read-back (expect usr $USR done 1 fuse_dna $FUSE_DNA)"

# 7 health over UART, 3 runs
"$PY" "$REPO/host/health_check.py" --port "$PORT" --expect-usr "$USR" --expect-dna "$DNA_PORT" \
    --latency 14 --golden-file model/golden/tmr12_expected.hex --expect-golden-sha256 22208d0547259bbe50c6a962883fb4e859332f40b301100ed287ad093a6092d4 --tmrd --iterations 12 --repeat 3 --out "$OUT/health_start" > "$OUT/health_start.console.txt" 2>&1
rc=$?
step "7 health uart rc=$rc: $(tail -1 "$OUT/health_start.console.txt")"
[ $rc -eq 0 ] && tail -1 "$OUT/health_start.console.txt" | grep -q '^HEALTH PASS' \
    || finish FAIL "health (uart)"

# 8 health over UDP, 3 runs: UDP read-back byte-equal to RD_OUT (health_check fails otherwise)
if [ "$READ" = udp ]; then
    "$PY" "$REPO/host/health_check.py" --port "$PORT" --expect-usr "$USR" --expect-dna "$DNA_PORT" \
        --latency 14 --golden-file model/golden/tmr12_expected.hex --expect-golden-sha256 22208d0547259bbe50c6a962883fb4e859332f40b301100ed287ad093a6092d4 --tmrd --iterations 12 --udp "$IFACE" --repeat 3 --out "$OUT/health_udp" > "$OUT/health_udp.console.txt" 2>&1
    rc=$?
    NEQ=$(cat "$OUT"/health_udp/health_*.json 2>/dev/null | grep -c '"udp_equal": true')
    step "8 health udp rc=$rc udp_equal_true $NEQ/3: $(tail -1 "$OUT/health_udp.console.txt")"
    [ $rc -eq 0 ] && [ "$NEQ" = 3 ] && tail -1 "$OUT/health_udp.console.txt" | grep -q '^HEALTH PASS' \
        || finish FAIL "health (udp) -- do not switch to uart on your own; report"
else
    step "8 skipped (READ=uart)"
fi

# 9 pairs
exp_class() {  # prints the experiment class, else the last shot class, else NONE
    "$PY" -I -c '
import json, sys
e = s = None
try:
    for ln in open(sys.argv[1], encoding="utf-8"):
        if ln.strip():
            r = json.loads(ln)
            c = r.get("device", {}).get("class")
            if r.get("kind") == "experiment" and c:
                e = c
            elif r.get("kind") == "shot" and c:
                s = c
except OSError:
    print("NOFILE"); sys.exit(0)
print(e or s or "NONE")' "$1"
}
repair_report() {  # prints plain when the last repair SEM report is exactly "O SC 02 O>", else other / none
    "$PY" -I -c '
import json, sys
o = None
try:
    for ln in open(sys.argv[1], encoding="utf-8"):
        if ln.strip():
            r = json.loads(ln)
            if r.get("kind") == "repair":
                o = " ".join(str(r.get("sem_O", "")).split())
except OSError:
    pass
print("none" if o is None else ("plain" if o == "O SC 02 O>" else "other"))' "$1"
}
NU=0; CONSEC=0; NDONE=0; STOP=""
for run in $(seq "$FROM" "$TO"); do
    LINE=$(awk -F'\t' -v i="$run" 'NR > 1 && $1 == i' "$PAIRS")
    PAIR=$(printf '%s' "$LINE" | cut -f2); CELL=$(printf '%s' "$LINE" | cut -f3)
    SEM1=$(printf '%s' "$LINE" | cut -f4); SEM2=$(printf '%s' "$LINE" | cut -f5)
    G1="$CELL|$(printf '%s' "$LINE" | cut -f8)|$(printf '%s' "$LINE" | cut -f10)|$(printf '%s' "$LINE" | cut -f12)"
    G2="$CELL|$(printf '%s' "$LINE" | cut -f9)|$(printf '%s' "$LINE" | cut -f11)|$(printf '%s' "$LINE" | cut -f13)"
    [ -n "$PAIR" ] && [ -n "$SEM1" ] && [ -n "$SEM2" ] || { STOP="run $run missing in the pair table"; break; }
    D="$RAW/exp/$PAIR"
    if [ -e "$D" ]; then STOP="$D already exists (no reruns)"; break; fi
    mkdir -p "$D"
    printf 'shot\tsem_n\tgroup\n%s_1\t%s\t%s\n%s_2\t%s\t%s\n' "$PAIR" "$SEM1" "$G1" "$PAIR" "$SEM2" "$G2" > "$D/target.tsv"
    "$PY" "$REPO/host/inject_tmr.py" --port "$PORT" --expect-usr "$USR" --expect-dna "$DNA_PORT" \
        --tmrd --latency 14 --golden-file model/golden/tmr12_expected.hex \
        --expect-golden-sha256 22208d0547259bbe50c6a962883fb4e859332f40b301100ed287ad093a6092d4 \
        "${UDPARG[@]}" --m 1 --targets "$D/target.tsv" --out "$D" > "$D/console.txt" 2>&1
    rc=$?
    CLS=$(exp_class "$D/seq.jsonl")
    REP=$(repair_report "$D/seq.jsonl")
    NDONE=$((NDONE + 1))
    step "9 $PAIR $CELL $SEM1+$SEM2 rc=$rc $CLS repair $REP | run diff_golden $(grep '^SHOT' "$D/console.txt" | grep -o 'diff_golden=[^ ]*' | cut -d= -f2 | paste -sd/ -)"
    if [ $rc -eq 0 ] && [ "$CLS" = OK ] && [ "$REP" = plain ]; then
        CONSEC=0
    elif [ $rc -eq 0 ] && [ "$CLS" = OK ]; then
        NU=$((NU + 1)); CONSEC=$((CONSEC + 1))
        program_check "$D/reprogram"
        prc=$?
        step "9 $PAIR U (repair SEM report $REP) reprogram rc=$prc: $(cat "$D/reprogram.readback.txt" 2>/dev/null); U $NU of $NDONE"
        [ $prc -eq 0 ] || { STOP="reprogram or read-back failed after $PAIR"; break; }
    elif [ $rc -eq 1 ] && [ "$CLS" = HEALTH_PRE_FAIL ]; then
        program_check "$D/reprogram"
        step "9 $PAIR reprogram rc=$?: $(cat "$D/reprogram.readback.txt" 2>/dev/null)"
        STOP="health pre failed before $PAIR (not injected)"; break
    elif [ $rc -eq 1 ]; then
        NU=$((NU + 1)); CONSEC=$((CONSEC + 1))
        program_check "$D/reprogram"
        prc=$?
        step "9 $PAIR U ($CLS) reprogram rc=$prc: $(cat "$D/reprogram.readback.txt" 2>/dev/null); U $NU of $NDONE"
        [ $prc -eq 0 ] || { STOP="reprogram or read-back failed after $PAIR"; break; }
    else
        program_check "$D/reprogram"
        step "9 $PAIR reprogram rc=$?: $(cat "$D/reprogram.readback.txt" 2>/dev/null)"
        STOP="unexpected rc $rc class $CLS at $PAIR"; break
    fi
    [ $CONSEC -ge 3 ] && { STOP="3 consecutive U ending at $PAIR"; break; }
    if [ $NU -ge 5 ] && [ $((NU * 50)) -gt $NDONE ]; then STOP="U $NU of $NDONE pairs (over 2%)"; break; fi
done
step "9 pairs done: attempted $NDONE of $((TO - FROM + 1)), U $NU${STOP:+; STOP: $STOP}"

# 10 end: leave the board on a clean TMR-D volatile configuration; one more health run
program_check "$E/end"
rc=$?
step "10 end program + read-back rc=$rc: $(cat "$E/end.readback.txt" 2>/dev/null)"
"$PY" "$REPO/host/health_check.py" --port "$PORT" --expect-usr "$USR" --expect-dna "$DNA_PORT" \
    --latency 14 --golden-file model/golden/tmr12_expected.hex --expect-golden-sha256 22208d0547259bbe50c6a962883fb4e859332f40b301100ed287ad093a6092d4 --tmrd --iterations 12 --repeat 1 --out "$OUT/health_end" > "$OUT/health_end.console.txt" 2>&1
hrc=$?
step "10 end health rc=$hrc: $(tail -1 "$OUT/health_end.console.txt")"

# 11 ledger over the raw records (OK / FAIL / U per pair, replication check); does not change any record
"$PY" -I "$REPO/analysis/multifault/tc2d_phase_b_ledger.py" --pairs "$PAIRS" --exp "$RAW/exp" \
    --from "$FROM" --to "$TO" --golden-raw-sha256 "$GOLD_RAW" --golden-file model/golden/tmr12_expected.hex --repo "$REPO" --out "$OUT/report" \
    > "$OUT/report/ledger_console.txt" 2>&1
step "11 ledger rc=$?: $(tail -1 "$OUT/report/ledger_console.txt")"

# 12 pack: small files of every pair; raw outputs only where they differ from the golden raw output;
#    the full raw tree goes into a tar on this host (path + SHA-256 in RAW_ARCHIVE.txt)
: > "$OUT/report/outputs_kept_on_host.tsv"
for run in $(seq "$FROM" "$TO"); do
    PAIR=$(printf 'tc2b_%03d' "$run"); D="$RAW/exp/$PAIR"; P="$OUT/exp/$PAIR"
    [ -d "$D" ] || continue
    mkdir -p "$P"
    for f in target.tsv console.txt manifest.json seq.jsonl; do [ -f "$D/$f" ] && cp "$D/$f" "$P/"; done
    for f in "$D"/reprogram.*; do [ -f "$f" ] && cp "$f" "$P/"; done
    [ -f "$D/xfer.jsonl" ] && gzip -n -9 -c "$D/xfer.jsonl" > "$P/xfer.jsonl.gz"
    for g in "$D"/shots/*.bin.gz; do
        [ -f "$g" ] || continue
        H=$(gzip -dc "$g" | sha256sum | cut -d' ' -f1)
        if [ "$H" = "$GOLD_RAW" ]; then
            printf '%s\t%s\t%s\n' "exp/$PAIR/shots/$(basename "$g")" "$(sha256sum "$g" | cut -d' ' -f1)" "$H" \
                >> "$OUT/report/outputs_kept_on_host.tsv"
        else
            mkdir -p "$P/shots"; cp "$g" "$P/shots/"
        fi
    done
done
TAR="$WORK/archive/tc2_${PART}_raw.tar"
tar -cf "$TAR" -C "$RAW" exp
trc=$?
{ echo "path $TAR"; echo "sha256 $(sha256sum "$TAR" | cut -d' ' -f1)"; echo "bytes $(stat -c %s "$TAR")";
  echo "content raw/exp/tc2b_* of runs $FROM..$TO (inject_tmr.py output, unmodified)"; } > "$OUT/RAW_ARCHIVE.txt"
N50=$(find "$OUT" -size +50M | wc -l)
NBIN=$(find "$OUT" \( -name '*.bit' -o -name '*.ebd' -o -name '*.ebc' -o -name '*.dcp' -o -name '*.tar' \) | wc -l)
step "12 pack: $(find "$OUT/exp" -type f | wc -l) files under exp/, $(wc -l < "$OUT/report/outputs_kept_on_host.tsv") golden outputs kept on host; over 50 MB $N50; build binaries $NBIN; tar rc=$trc archive $(sed -n 2p "$OUT/RAW_ARCHIVE.txt")"
[ "$N50" = 0 ] && [ "$NBIN" = 0 ] || finish FAIL "results hygiene"
[ $trc -eq 0 ] && sed -n 2p "$OUT/RAW_ARCHIVE.txt" | grep -qE '^sha256 [0-9a-f]{64}$' || finish FAIL "raw archive"
[ -z "$STOP" ] || finish FAIL "stopped: $STOP"
[ $rc -eq 0 ] && [ $hrc -eq 0 ] || finish FAIL "end reprogram or end health"
finish ok

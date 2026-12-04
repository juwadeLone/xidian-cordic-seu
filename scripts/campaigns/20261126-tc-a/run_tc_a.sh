#!/bin/bash
# Task 20261122-tmr-a: Tc2-D phase A single-fault pool (multi-fault scheme v0 section 4; D145, D162, D166).
# Bitstream: rounding-fixed Tc2-D build, USR_ACCESS c5e90007.  Targets: targets/phase_a_targets.tsv
# (5,000 dev bits, uniform, frozen split of D162, X1Y6 constant-net bits excluded).
#   part A1 = shots 1..200 (pilot), part A2 = shots 201..5000; each part is dispatched on its own.
#
#   bash run_tc_a.sh <repo = worktree at the task commit> <results dir> <work dir> <A1|A2>
#
# One host/inject_tmr.py invocation per shot = one single-shot experiment (no code change):
#   health pre (golden, TMR_STAT flags 0) -> SEM I, N <addr> -> one RUN (m 1, whole S image, latency 14),
#   read-back, TMR_STAT -> SEM I, N <addr> again (flips the bit back) -> S, O (no essential-bit error)
#   -> health post (golden, flags 0).
# rc 0 = the shot is labelled later from its record (N/T/F); rc 1 = U: volatile reprogram + JTAG
# read-back, then the next shot; except class HEALTH_PRE_FAIL, which stops the part (the board was
# not healthy before an injection).  Stop rules in TASK.md section 5.
# Raw records go to <work dir>/raw/exp/<shot>/; <results dir> receives the packed set (step 12).
# NO configuration flash, NO rebuild, no code / parameter / target / verdict changes, no retries.
#
# Environment (defaults = TASK.md section 2): VIVADO VENV PORT USR FUSE_DNA DNA_PORT BIT SPLIT READ IFACE
# One line per step in <results dir>/steps.log; the last is TC2_<part> DONE ok | FAIL <why>.
#    1 manifest           2 environment          3 bitstream + split identity    4 targets + guard
#    5 busy check         6 program + read-back  7 health (UART)                 8 health (UDP, READ=udp)
#    9 shots              10 end: reprogram, read-back, health                  11 ledger
#   12 pack + hygiene
set -u
export LC_ALL=C
REPO=$(cd "$1" && pwd); OUT=$2; WORK=$3; PART=$4
case "$PART" in
    A1) FROM=1;   TO=200 ;;
    A2) FROM=201; TO=5000 ;;
    *) echo "part must be A1 or A2"; exit 64 ;;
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
EXCL_SHA=bce6ad871c4a6874f70a9505ed65d1791bb224ac9796f47c7bc711b36b7ed137
GOLD_RAW=161c0f4179dcf36394adca04fe9cef03f1a8aeca427741d2a25892eab432d773
HEALTH_OUT=d946a76766588c3a256b99dddb1f4b78adbee1d59dac21384b5c38cbd54b6f3a
TASKREL=campaigns/20261126-tc-a/task
TG="$REPO/$TASKREL/targets/phase_a_targets.tsv"
PY="$VENV/bin/python"
case "$READ" in udp) UDPARG=(--udp "$IFACE") ;; uart) UDPARG=() ;; *) echo "READ must be udp or uart"; exit 64 ;; esac
RAW="$WORK/raw"
mkdir -p "$OUT/env" "$OUT/report" "$RAW/exp" "$WORK/archive"
E="$OUT/env"
LOG="$OUT/steps.log"; : > "$LOG"
step() { echo "$(date -u +%FT%TZ) $*" | tee -a "$LOG"; }
finish() { step "TC2_$PART DONE $*"; [ "$1" = ok ] && exit 0 || exit 1; }
programmed() { grep -o 'K7_VOLATILE_PROGRAMMED.*' "$1" | head -1; }

step "start part $PART shots $FROM..$TO; repo $REPO; head $(git -C "$REPO" rev-parse HEAD); read $READ ${UDPARG[*]:-}; port $PORT; usr $USR; bit $BIT; work $WORK"

# 1 manifest of the task (paths relative to the repository root, as in the D4 card)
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
# host tests (11, as D4); the venv has no pytest -> the system python3, as in d1, d2, D4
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

# 4 targets: regenerate from the host split and require byte equality; every bit dev, in an injected
#   plane, not in the X1Y6 list (the generator refuses otherwise); then holdout_guard once over all 5,000
"$PY" -I "$REPO/analysis/multifault/tc2d_phase_a_targets.py" --split "$SPLIT" \
    --exclude "$REPO/analysis/multifault/tc2d_x1y6_const_bits.tsv" --n 5000 \
    --expect-content-sha256 "$SPLIT_CONTENT_SHA" --expect-exclude-sha256 "$EXCL_SHA" \
    --check "$TG" > "$E/targets_check.txt" 2>&1
rc=$?
step "4a targets rc=$rc: $(tail -1 "$E/targets_check.txt")"
[ $rc -eq 0 ] && tail -1 "$E/targets_check.txt" | grep -q '^TC2D_PHASE_A_TARGETS ok n 5000 ' \
    || finish FAIL "targets check"
awk -F'\t' 'NR > 1 { print $3 }' "$TG" > "$E/targets_sem_n.txt"
"$PY" "$REPO/mapping/holdout_guard.py" --split "$SPLIT" --expect-split-sha256 "$SPLIT_SHA" \
    --targets "$E/targets_sem_n.txt" --repo "$REPO" > "$E/holdout_guard.txt" 2>&1
rc=$?
step "4b holdout_guard rc=$rc: $(tail -1 "$E/holdout_guard.txt")"
[ $rc -eq 0 ] && tail -1 "$E/holdout_guard.txt" | grep -qE "^HOLDOUT_GUARD ok split_sha256 $SPLIT_SHA dev 5000$" \
    || finish FAIL "holdout_guard (every target must be dev)"

# 5 busy check (same rules as run_tmr_t45.sh step 4)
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

# 7 health over UART, 3 runs (same checks as D4)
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

# 9 shots
exp_class() {  # prints the experiment class, else the shot class, else NONE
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
NU=0; CONSEC=0; NDONE=0; STOP=""
for idx in $(seq "$FROM" "$TO"); do
    LINE=$(awk -F'\t' -v i="$idx" 'NR > 1 && $1 == i' "$TG")
    SHOT=$(printf '%s' "$LINE" | cut -f2); SEM=$(printf '%s' "$LINE" | cut -f3)
    GRP="$(printf '%s' "$LINE" | cut -f6)|$(printf '%s' "$LINE" | cut -f8)|$(printf '%s' "$LINE" | cut -f9)"
    [ -n "$SHOT" ] && [ -n "$SEM" ] || { STOP="target $idx missing in the targets file"; break; }
    D="$RAW/exp/$SHOT"
    if [ -e "$D" ]; then STOP="$D already exists (no reruns)"; break; fi
    mkdir -p "$D"
    printf 'shot\tsem_n\tgroup\n%s\t%s\t%s\n' "$SHOT" "$SEM" "$GRP" > "$D/target.tsv"
    "$PY" "$REPO/host/inject_tmr.py" --port "$PORT" --expect-usr "$USR" --expect-dna "$DNA_PORT" \
        --tmrd --latency 14 --golden-file model/golden/tmr12_expected.hex \
        --expect-golden-sha256 22208d0547259bbe50c6a962883fb4e859332f40b301100ed287ad093a6092d4 \
        "${UDPARG[@]}" --m 1 --targets "$D/target.tsv" --out "$D" > "$D/console.txt" 2>&1
    rc=$?
    CLS=$(exp_class "$D/seq.jsonl")
    NDONE=$((NDONE + 1))
    step "9 $SHOT $SEM rc=$rc $CLS | $(grep -m1 '^SHOT' "$D/console.txt" | cut -d' ' -f4-)"
    if [ $rc -eq 0 ] && [ "$CLS" = OK ]; then
        CONSEC=0
    elif [ $rc -eq 1 ] && [ "$CLS" = HEALTH_PRE_FAIL ]; then
        program_check "$D/reprogram"
        step "9 $SHOT reprogram rc=$?: $(cat "$D/reprogram.readback.txt" 2>/dev/null)"
        STOP="health pre failed before $SHOT (not injected)"; break
    elif [ $rc -eq 1 ]; then
        NU=$((NU + 1)); CONSEC=$((CONSEC + 1))
        program_check "$D/reprogram"
        prc=$?
        step "9 $SHOT U ($CLS) reprogram rc=$prc: $(cat "$D/reprogram.readback.txt" 2>/dev/null); U $NU of $NDONE"
        [ $prc -eq 0 ] || { STOP="reprogram or read-back failed after $SHOT"; break; }
    else
        program_check "$D/reprogram"
        step "9 $SHOT reprogram rc=$?: $(cat "$D/reprogram.readback.txt" 2>/dev/null)"
        STOP="unexpected rc $rc class $CLS at $SHOT"; break
    fi
    [ $CONSEC -ge 3 ] && { STOP="3 consecutive U ending at $SHOT"; break; }
    if [ $NU -ge 5 ] && [ $((NU * 50)) -gt $NDONE ]; then STOP="U $NU of $NDONE shots (over 2%)"; break; fi
done
step "9 shots done: attempted $NDONE of $((TO - FROM + 1)), U $NU${STOP:+; STOP: $STOP}"

# 10 end: leave the board on a clean TMR-D volatile configuration; one more health run
program_check "$E/end"
rc=$?
step "10 end program + read-back rc=$rc: $(cat "$E/end.readback.txt" 2>/dev/null)"
"$PY" "$REPO/host/health_check.py" --port "$PORT" --expect-usr "$USR" --expect-dna "$DNA_PORT" \
    --latency 14 --golden-file model/golden/tmr12_expected.hex --expect-golden-sha256 22208d0547259bbe50c6a962883fb4e859332f40b301100ed287ad093a6092d4 --tmrd --iterations 12 --repeat 1 --out "$OUT/health_end" > "$OUT/health_end.console.txt" 2>&1
hrc=$?
step "10 end health rc=$hrc: $(tail -1 "$OUT/health_end.console.txt")"

# 11 ledger over the raw records (labels N/T/F/U, mapping check); does not change any record
"$PY" -I "$REPO/analysis/multifault/tc2d_phase_a_ledger.py" --targets "$TG" --exp "$RAW/exp" \
    --from "$FROM" --to "$TO" --golden-raw-sha256 "$GOLD_RAW" --golden-file model/golden/tmr12_expected.hex --repo "$REPO" --out "$OUT/report" \
    > "$OUT/report/ledger_console.txt" 2>&1
step "11 ledger rc=$?: $(tail -1 "$OUT/report/ledger_console.txt")"

# 12 pack: small files of every shot; raw outputs only where they differ from the golden raw output;
#    the full raw tree goes into a tar on this host (path + SHA-256 in RAW_ARCHIVE.txt)
: > "$OUT/report/outputs_kept_on_host.tsv"
for idx in $(seq "$FROM" "$TO"); do
    SHOT=$(printf 'tc2a_%05d' "$idx"); D="$RAW/exp/$SHOT"; P="$OUT/exp/$SHOT"
    [ -d "$D" ] || continue
    mkdir -p "$P"
    for f in target.tsv console.txt manifest.json seq.jsonl; do [ -f "$D/$f" ] && cp "$D/$f" "$P/"; done
    for f in "$D"/reprogram.*; do [ -f "$f" ] && cp "$f" "$P/"; done
    [ -f "$D/xfer.jsonl" ] && gzip -n -9 -c "$D/xfer.jsonl" > "$P/xfer.jsonl.gz"
    for g in "$D"/shots/*.bin.gz; do
        [ -f "$g" ] || continue
        H=$(gzip -dc "$g" | sha256sum | cut -d' ' -f1)
        if [ "$H" = "$GOLD_RAW" ]; then
            printf '%s\t%s\t%s\n' "exp/$SHOT/shots/$(basename "$g")" "$(sha256sum "$g" | cut -d' ' -f1)" "$H" \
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
  echo "content raw/exp/tc2a_* of shots $FROM..$TO (inject_tmr.py output, unmodified)"; } > "$OUT/RAW_ARCHIVE.txt"
N50=$(find "$OUT" -size +50M | wc -l)
NBIN=$(find "$OUT" \( -name '*.bit' -o -name '*.ebd' -o -name '*.ebc' -o -name '*.dcp' -o -name '*.tar' \) | wc -l)
step "12 pack: $(find "$OUT/exp" -type f | wc -l) files under exp/, $(wc -l < "$OUT/report/outputs_kept_on_host.tsv") golden outputs kept on host; over 50 MB $N50; build binaries $NBIN; tar rc=$trc archive $(sed -n 2p "$OUT/RAW_ARCHIVE.txt")"
[ "$N50" = 0 ] && [ "$NBIN" = 0 ] || finish FAIL "results hygiene"
[ $trc -eq 0 ] && sed -n 2p "$OUT/RAW_ARCHIVE.txt" | grep -qE '^sha256 [0-9a-f]{64}$' || finish FAIL "raw archive"
[ -z "$STOP" ] || finish FAIL "stopped: $STOP"
[ $rc -eq 0 ] && [ $hrc -eq 0 ] || finish FAIL "end reprogram or end health"
finish ok

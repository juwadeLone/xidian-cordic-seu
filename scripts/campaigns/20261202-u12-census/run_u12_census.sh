#!/bin/bash
# Task 20261202-u12-census: gate G4 of the unprotected 12-stage baseline (scheme
# docs/protection_prestudy/12级无防护基线方案_v0.md sections 4, 5): essential-bit census of the u12 build, the
# grouping of the 13-stage baseline (mapping/subclasses.py) and the target draw (analysis/unp12/u12_targets.py).
# Read only: a Vivado query of the routed checkpoint (opened, never saved) and offline Python.  No synthesis, no
# implementation, no board operation, no injection, no fault simulation.  Derived from
# campaigns/20261110-lab-census1/task/run_census1.sh (c5e10004), with the expected DUT columns and primitive count
# taken from the u12 build's region check (task 20261202-u12-build), not those of build3.
#
#   BUILD=<u12 build dir> bash run_u12_census.sh <repo at the task commit> <results dir> <work dir outside the repo>
#
# Inputs in this directory (filled from the u12 build results before dispatch):
#   build_artifacts.sha256   the four artifact hashes (bit, ebd, ebc, routed dcp), as in the build results
#   build_region.txt         two lines from the build's region_check_summary: dut_column_list, dut_primitives
# Steps (last line U12_CENSUS DONE ok | FAIL <why>):
#   1 manifest   2 build artifacts   3 Vivado dump of X0Y1   4 dump criteria, dcp unchanged
#   5 census     6 census criteria   7 offline re-run byte-identical
#   8 grouping (subclasses.py)       9 targets (u12_targets.py: population, exclusions, no unrecognised role, 5,000)
#  10 results: dump (gzip), census, split (if <= 50 MB, else host path + SHA-256), targets; hygiene; MANIFEST
set -u
export LC_ALL=C
REPO=$(cd "$1" && pwd); OUT=$2; WORK=$3
VIVADO=${VIVADO:-/tools/Xilinx/Vivado/2018.3/bin/vivado}
VENV=${VENV:-$HOME/l/cordic_seu_work/venv}
BUILD=${BUILD:?set BUILD (TASK.md section 2)}
TASKREL=campaigns/20261202-u12-census/task
T=$REPO/$TASKREL
COLS=$(awk '$1 == "dut_column_list" { $1 = ""; sub(/^ /, ""); print }' "$T/build_region.txt")
NPRIM=$(awk '$1 == "dut_primitives" { print $2 }' "$T/build_region.txt")
TOP=cseu_u12_top
mkdir -p "$OUT/env" "$OUT/dump" "$OUT/census" "$OUT/split" "$OUT/targets" "$WORK"
OUT=$(cd "$OUT" && pwd); WORK=$(cd "$WORK" && pwd)
E=$OUT/env; D=$WORK/dump
: > "$OUT/steps.log"; : > "$OUT/COMMANDS.txt"
step() { echo "$(date -u +%FT%TZ) $*" | tee -a "$OUT/steps.log"; }
cmd() { printf '%s\n' "$*" >> "$OUT/COMMANDS.txt"; }
manifest_out() { ( cd "$OUT" && find . -type f ! -name MANIFEST.sha256 | LC_ALL=C sort | sed 's|^\./||' \
                   | xargs -r -d '\n' sha256sum ) > "$OUT/MANIFEST.sha256"; }
finish() { step "U12_CENSUS DONE $*"; manifest_out; [ "$1" = ok ] && exit 0 || exit 1; }

step "start; repo $REPO; head $(git -C "$REPO" rev-parse HEAD); build $BUILD; work $WORK; cols [$COLS] primitives $NPRIM"
[ -n "$COLS" ] && [ -n "$NPRIM" ] || finish FAIL "build_region.txt incomplete"

# 1
( cd "$REPO" && sha256sum -c "$TASKREL/MANIFEST.sha256" ) > "$E/check_manifest.txt" 2>&1
rc=$?
step "1 manifest rc=$rc ($(grep -c ': OK$' "$E/check_manifest.txt") files OK)"
[ $rc -eq 0 ] || finish FAIL "hash mismatch, see env/check_manifest.txt"
{ "$VIVADO" -version 2>&1 | head -2; "$VENV/bin/python" --version; git -C "$REPO" status --short; } > "$E/environment.txt" 2>&1

# 2
( cd "$BUILD" && sha256sum -c "$T/build_artifacts.sha256" ) > "$E/check_artifacts.txt" 2>&1
rc=$?
step "2 build artifacts rc=$rc ($(grep -c ': OK$' "$E/check_artifacts.txt") of 4 OK) in $BUILD"
[ $rc -eq 0 ] || finish FAIL "build artifacts differ from the build results (do NOT rebuild; report)"
EBD_SHA=$(awk '$2 == "'$TOP'.ebd" { print $1 }' "$T/build_artifacts.sha256")
EBC_SHA=$(awk '$2 == "'$TOP'.ebc" { print $1 }' "$T/build_artifacts.sha256")

# 3
rm -rf "$D"
cmd "(cd $WORK && $VIVADO -mode batch -nojournal -log $WORK/dump.vivado.log -source $REPO/mapping/census_dump.tcl -tclargs $BUILD/${TOP}_routed.dcp $D X0Y1)"
( cd "$WORK" && "$VIVADO" -mode batch -nojournal -log "$WORK/dump.vivado.log" \
    -source "$REPO/mapping/census_dump.tcl" -tclargs "$BUILD/${TOP}_routed.dcp" "$D" X0Y1 ) \
    > "$WORK/dump.console.txt" 2>&1
rc=$?
grep -h '^CENSUS_DUMP' "$WORK/dump.console.txt" > "$OUT/dump/dump_summary.txt"
step "3 dump rc=$rc: $(grep -v dut_column_list "$OUT/dump/dump_summary.txt" | sed 's/^CENSUS_DUMP //' | tr '\n' ';')"
grep -q '^CENSUS_DUMP done ok' "$OUT/dump/dump_summary.txt" || finish FAIL "Vivado dump did not finish"

# 4
( cd "$BUILD" && sha256sum -c "$T/build_artifacts.sha256" ) > "$E/check_artifacts_after_dump.txt" 2>&1
rc=$?
DCOLS=$(awk -F'\t' '$1 == "dut_column_list" { print $2 }' "$D/census_dump.meta.tsv")
dv() { awk -F'\t' -v k="$1" '$1 == k { print $2 }' "$D/census_dump.meta.tsv"; }
step "4 artifacts after dump rc=$rc; dut_primitives $(dv dut_primitives) dut_columns $(dv dut_columns) off_grid $(dv dut_cells_off_grid) outside_region $(dv dut_cells_outside_region)"
BAD=""
[ $rc -eq 0 ] || BAD="$BAD artifacts_changed"
[ "$DCOLS" = "$COLS" ] || BAD="$BAD dut_column_list=[$DCOLS]"
[ "$(dv dut_primitives)" = "$NPRIM" ] || BAD="$BAD dut_primitives=$(dv dut_primitives)"
[ "$(dv dut_cells_off_grid)" = 0 ] || BAD="$BAD dut_cells_off_grid"
[ "$(dv dut_cells_outside_region)" = 0 ] || BAD="$BAD dut_cells_outside_region"
[ "$(dv vivado_version)" = 2018.3 ] || BAD="$BAD vivado_version=$(dv vivado_version)"
[ -z "$BAD" ] || finish FAIL "dump criteria:$BAD"

# 5, 6
cmd "$VENV/bin/python $REPO/mapping/census.py --ebd $BUILD/$TOP.ebd --ebc $BUILD/$TOP.ebc --dump $D --out $OUT/census --expect-ebd-sha256 $EBD_SHA --expect-ebc-sha256 $EBC_SHA --expect-columns '$COLS'"
"$VENV/bin/python" "$REPO/mapping/census.py" --ebd "$BUILD/$TOP.ebd" --ebc "$BUILD/$TOP.ebc" \
    --dump "$D" --out "$OUT/census" --expect-ebd-sha256 "$EBD_SHA" --expect-ebc-sha256 "$EBC_SHA" \
    --expect-columns "$COLS" > "$OUT/census/census_console.txt" 2>&1
rc=$?
step "5 census rc=$rc: $(grep -h '^CENSUS' "$OUT/census/census_console.txt" | grep -v -e dut_column_list -e sha256 -e frame_table | sed 's/^CENSUS //' | tr '\n' ';')"
grep -q '^CENSUS done ok' "$OUT/census/census_console.txt" \
    || finish FAIL "census criteria: $(grep -h '^CENSUS done' "$OUT/census/census_console.txt")"
step "6 census criteria ok"

# 7
rm -rf "$WORK/census_rerun"
"$VENV/bin/python" "$REPO/mapping/census.py" --frames "$OUT/census/frames_region.tsv.gz" --dump "$D" \
    --out "$WORK/census_rerun" --expect-columns "$COLS" > "$E/census_rerun_console.txt" 2>&1
rc=$?
SAME=""
for f in census_bits.tsv.gz selfcheck.json; do cmp -s "$OUT/census/$f" "$WORK/census_rerun/$f" || SAME="$SAME $f"; done
step "7 rerun from extract rc=$rc; differing:${SAME:- none}"
[ $rc -eq 0 ] && [ -z "$SAME" ] || finish FAIL "offline re-run does not reproduce the census:$SAME"
BITS_SHA=$(gzip -dc "$OUT/census/census_bits.tsv.gz" | sha256sum | cut -d' ' -f1)
echo "census_bits_content_sha256 $BITS_SHA" > "$OUT/census/census_bits_content.sha256"

# 8 grouping (rules of the 13-stage baseline, unchanged)
rm -rf "$WORK/split"
cmd "$VENV/bin/python $REPO/mapping/subclasses.py --census $OUT/census --out $WORK/split --expect-bits-sha256 $BITS_SHA"
"$VENV/bin/python" "$REPO/mapping/subclasses.py" --census "$OUT/census" --out "$WORK/split" \
    --expect-bits-sha256 "$BITS_SHA" > "$OUT/split/subclass_console.txt" 2>&1
rc=$?
cp "$WORK/split/subclass_summary.json" "$OUT/split/" 2>/dev/null
step "8 subclasses rc=$rc: $(grep -h '^SUBCLASS population_bits\|^SUBCLASS done' "$OUT/split/subclass_console.txt" | tr '\n' ';')"
grep -q '^SUBCLASS done ok' "$OUT/split/subclass_console.txt" || finish FAIL "subclasses.py did not pass"
SPLIT_GZ_SHA=$(sha256sum "$WORK/split/subclass_bits.tsv.gz" | cut -d' ' -f1)
SPLIT_SHA=$(gzip -dc "$WORK/split/subclass_bits.tsv.gz" | sha256sum | cut -d' ' -f1)
if [ "$(stat -c %s "$WORK/split/subclass_bits.tsv.gz")" -le 50000000 ]; then
    cp "$WORK/split/subclass_bits.tsv.gz" "$OUT/split/"; kept=pushed
else
    kept=host_only
fi
{ echo -e "path\t$WORK/split/subclass_bits.tsv.gz"; echo -e "sha256\t$SPLIT_GZ_SHA"; echo -e "content_sha256\t$SPLIT_SHA";
  echo -e "bytes\t$(stat -c %s "$WORK/split/subclass_bits.tsv.gz")"; echo -e "copy\t$kept"; } > "$OUT/split/subclass_bits_file.tsv"

# 9 targets (whole population, no dev / hold-out split; scheme section 5)
cmd "$VENV/bin/python -I $REPO/analysis/unp12/u12_targets.py --split $WORK/split/subclass_bits.tsv.gz --census-bits-sha256 $BITS_SHA --expect-split-content-sha256 $SPLIT_SHA --n 5000 --out $OUT/targets/u12_targets.tsv"
"$VENV/bin/python" -I "$REPO/analysis/unp12/u12_targets.py" --split "$WORK/split/subclass_bits.tsv.gz" \
    --census-bits-sha256 "$BITS_SHA" --expect-split-content-sha256 "$SPLIT_SHA" --n 5000 \
    --out "$OUT/targets/u12_targets.tsv" > "$OUT/targets/targets_console.txt" 2>&1
rc=$?
step "9 targets rc=$rc: $(grep -h 'U12_TARGETS population\|U12_TARGETS unrecognised_roles\|U12_TARGETS ok\|U12_TARGETS FAIL' "$OUT/targets/targets_console.txt" | tr '\n' ';')"
[ $rc -eq 0 ] && tail -1 "$OUT/targets/targets_console.txt" | grep -q '^U12_TARGETS ok n 5000 ' \
    || finish FAIL "targets (an unrecognised role stops here: the shell net names differ from the census rules; report)"

# 10
for f in sites cells luts lutpins pips; do gzip -nc "$D/census_dump.$f.tsv" > "$OUT/dump/census_dump.$f.tsv.gz"; done
cp "$D/census_dump.meta.tsv" "$OUT/dump/"
gzip -nc "$WORK/dump.console.txt" > "$OUT/dump/dump.console.txt.gz"
gzip -nc "$WORK/dump.vivado.log" > "$OUT/dump/dump.vivado.log.gz"
BIG=$(find "$OUT" -size +50M | tr '\n' ' ')
BIN=$(find "$OUT" \( -name '*.bit' -o -name '*.ebd' -o -name '*.ebc' -o -name '*.dcp' \) | tr '\n' ' ')
step "10 results $(du -sh "$OUT" | cut -f1); split $kept; over 50 MB: ${BIG:-none}; build binaries: ${BIN:-none}"
[ -z "$BIG$BIN" ] || finish FAIL "results hold a file over 50 MB or a build binary"
finish ok

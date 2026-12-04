#!/bin/bash
# Tc2-D census / observer-pip analysis / dev-holdout split.  Inputs are the routed
# Tc2-D bit artifacts; no board access.  Vivado 2018.3 + Python3, standard library.
set -u
SRC=$1; BUILD=$2; OUT=$3
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
PY=${PY:-python3}
VIVADO=/tools/Xilinx/Vivado/2018.3/bin/vivado
DCP=$BUILD/cseu_tc2d_top_routed.dcp
EBD=$BUILD/cseu_tc2d_top.ebd
EBC=$BUILD/cseu_tc2d_top.ebc
for f in "$DCP" "$EBD" "$EBC"; do [ -f "$f" ] || { echo "CENSUS missing $f"; exit 1; }; done
mkdir -p "$OUT/dump" "$OUT/pip_loads" "$OUT/census" "$OUT/census_rerun" "$OUT/split"
sha256sum "$DCP" "$EBD" "$EBC" > "$OUT/input_artifacts.sha256"
DCP_SHA=$(cut -d' ' -f1 "$OUT/input_artifacts.sha256" | head -1)
EBD_SHA=$(sed -n '2p' "$OUT/input_artifacts.sha256" | cut -d' ' -f1)
EBC_SHA=$(sed -n '3p' "$OUT/input_artifacts.sha256" | cut -d' ' -f1)
echo "$(date -u +%FT%TZ) census dump start" >> "$OUT/steps.log"
$VIVADO -mode batch -nojournal -log "$OUT/dump/census_dump.log" \
  -source "$SRC/mapping/census_dump.tcl" -tclargs "$DCP" "$OUT/dump" "X0Y0 X0Y1 X0Y5 X0Y6 X1Y6" \
  > "$OUT/dump/console.txt" 2>&1 || exit 1
grep -q 'CENSUS_DUMP done ok' "$OUT/dump/console.txt" || { echo CENSUS_DUMP_FAIL; exit 1; }
echo "$(date -u +%FT%TZ) pip loads start" >> "$OUT/steps.log"
$VIVADO -mode batch -nojournal -log "$OUT/pip_loads/tc2d_pip_loads.log" \
  -source "$SRC/mapping/tc2d_pip_loads.tcl" -tclargs "$DCP" "$OUT/pip_loads" "$DCP_SHA" \
  > "$OUT/pip_loads/console.txt" 2>&1 || exit 1
grep -q 'TC2D_PIP_LOADS .*done ok' "$OUT/pip_loads/console.txt" || { echo TC2D_PIP_LOADS_FAIL; exit 1; }
echo "$(date -u +%FT%TZ) census start" >> "$OUT/steps.log"
$PY "$SRC/mapping/census_tc2d.py" --ebd "$EBD" --ebc "$EBC" --dump "$OUT/dump" \
  --obs-pips "$OUT/pip_loads/tc2d_pip_loads.tsv" --out "$OUT/census" \
  --expect-ebd-sha256 "$EBD_SHA" --expect-ebc-sha256 "$EBC_SHA" \
  > "$OUT/census/console.txt" 2>&1 || exit 1
grep -q '^CENSUS done ok' "$OUT/census/console.txt" || { echo CENSUS_FAIL; tail -20 "$OUT/census/console.txt"; exit 1; }
BITS_SHA=$(gzip -dc "$OUT/census/census_bits.tsv.gz" | sha256sum | cut -d' ' -f1)
echo "$(date -u +%FT%TZ) census offline rerun start bits_sha $BITS_SHA" >> "$OUT/steps.log"
$PY "$SRC/mapping/census_tc2d.py" --frames "$OUT/census/frames_region.tsv.gz" --dump "$OUT/dump" \
  --obs-pips "$OUT/pip_loads/tc2d_pip_loads.tsv" --out "$OUT/census_rerun" \
  > "$OUT/census_rerun/console.txt" 2>&1 || exit 1
cmp -s "$OUT/census/census_bits.tsv.gz" "$OUT/census_rerun/census_bits.tsv.gz" || { echo CENSUS_RERUN_DIFF; exit 1; }
echo "$(date -u +%FT%TZ) split start" >> "$OUT/steps.log"
$PY "$SRC/mapping/subclasses_tc2d.py" --census "$OUT/census" --out "$OUT/split" \
  --expect-bits-sha256 "$BITS_SHA" > "$OUT/split/console.txt" 2>&1 || exit 1
grep -q '^SUBCLASS_TMRD done ok' "$OUT/split/console.txt" || { echo SUBCLASS_FAIL; tail -20 "$OUT/split/console.txt"; exit 1; }
echo "$(date -u +%FT%TZ) const exclusion start" >> "$OUT/steps.log"
$PY "$SRC/analysis/multifault/tmrd_x1y6_const_bits.py" "$OUT/census/census_bits.tsv.gz" \
  "$OUT/dump/census_dump.pips.tsv.gz" "$OUT/x1y6_const_bits.tsv" > "$OUT/const_console.txt" 2>&1 || exit 1
grep -q '^TMRD_X1Y6_CONST ok' "$OUT/const_console.txt" || { echo CONST_EXCLUSION_FAIL; exit 1; }
echo "$(date -u +%FT%TZ) TC2D_CENSUS done ok" >> "$OUT/steps.log"
echo TC2D_CENSUS done ok

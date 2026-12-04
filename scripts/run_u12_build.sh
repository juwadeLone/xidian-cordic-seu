#!/bin/bash
# Gates G1 and G2 of the unprotected 12-stage baseline (scheme docs/protection_prestudy/12级无防护基线方案_v0.md
# sections 3, 4; task campaigns/20261202-u12-build): RTL gate (constants + xsim over all 4,096 phase codes),
# Vivado 2018.3 routed build of cseu_u12_top, DUT qualification (SRL / LUTRAM / DSP / BRAM 0), timing at
# 100 MHz, region check (the build3 rules of the 13-stage baseline), artifact hashes.
# No census, no board operation, no injection.  Derived from scripts/run_tmr12_campaign.sh.
#   bash scripts/run_u12_build.sh <repo> <results dir> <work dir> <usr_access>
set -u
export LC_ALL=C
REPO=$(cd "$1" && pwd); OUT=$2; WORK=$3; USR=$4
VIVADO=${VIVADO:-/tools/Xilinx/Vivado/2018.3/bin/vivado}
THREADS=${THREADS:-24}
TOP=cseu_u12_top
mkdir -p "$OUT/env" "$OUT/sim/u12" "$OUT/build" "$WORK"
OUT=$(cd "$OUT" && pwd); WORK=$(cd "$WORK" && pwd)
B=$WORK/build
: > "$OUT/steps.log"
: > "$OUT/COMMANDS.txt"
step() { echo "$(date -u +%FT%TZ) $*" | tee -a "$OUT/steps.log"; }
cmdlog() { printf '%s\n' "$*" >> "$OUT/COMMANDS.txt"; }
# provisional results MANIFEST (the lab regenerates it after RESULT.md / SOURCE.txt / console.log, TASK.md section 6);
# a results file over 50 MB turns the result into FAIL
manifest_out() { ( cd "$OUT" && find . -type f ! -name MANIFEST.sha256 | LC_ALL=C sort | sed 's|^\./||' \
                   | xargs -r -d '\n' sha256sum ) > "$OUT/MANIFEST.sha256"; }
finish() {
  local big; big=$(find "$OUT" -type f -size +50M | tr '\n' ' ')
  if [ -n "$big" ]; then step "results files over 50 MB: $big"; [ "$1" = ok ] && set -- FAIL "results file over 50 MB"; fi
  step "U12_BUILD DONE $*"; manifest_out; [ "$1" = ok ] && exit 0 || exit 1
}
step "start top $TOP usr $USR threads $THREADS repo $REPO head $(git -C "$REPO" rev-parse HEAD) work $WORK"
{
  echo "date_utc $(date -u +%FT%TZ)"
  "$VIVADO" -version 2>&1 | head -3
  python3 --version 2>&1
  git -C "$REPO" rev-parse HEAD
  git -C "$REPO" status --short
  df -h "$WORK" | tail -1
  echo "nproc $(nproc)"
  echo "usr_access $USR"
} > "$OUT/env/environment.txt" 2>&1
"$VIVADO" -version 2>&1 | head -1 | grep -q 'v2018.3' || finish FAIL "Vivado is not v2018.3"

# 1 G1: constants + RTL xsim (all 4,096 codes, three ce patterns, latency 14)
cmdlog "bash $REPO/sim/run_u12_tb.sh $WORK/u12"
bash "$REPO/sim/run_u12_tb.sh" "$WORK/u12" > "$OUT/sim/u12/console.txt" 2>&1
rc=$?
cp "$WORK/u12/xsim.log" "$WORK/u12/constants.txt" "$WORK"/u12/*.vh "$WORK"/u12/*.json "$OUT/sim/u12/" 2>/dev/null
for f in xvlog.out xelab.out; do [ -f "$WORK/u12/$f" ] && gzip -nc "$WORK/u12/$f" > "$OUT/sim/u12/$f.gz"; done
step "1 G1 rc=$rc: $(tail -1 "$WORK/u12/constants.txt" 2>/dev/null) | $(grep -h '^TB_U12 [0-9]' "$WORK/u12/xsim.log" 2>/dev/null | tr '\n' ';') $(grep -h '^TB_U12 DONE' "$WORK/u12/xsim.log" 2>/dev/null | tail -1)"
[ $rc -eq 0 ] && grep -q '^TB_U12 DONE PASS' "$WORK/u12/xsim.log" 2>/dev/null || finish FAIL "G1 (constants or RTL simulation) not PASS"
[ "$(grep -c '^TB_U12 [012] PASS .* codes=4096 of 4096$' "$WORK/u12/xsim.log")" = 3 ] || finish FAIL "G1 coverage: not 3 modes with 4096 of 4096 codes"

# 2 routed build
mkdir -p "$B"
cmdlog "(cd $WORK && $VIVADO -mode batch -nojournal -log $B/build.log -source $REPO/vivado/build_cseu_u12.tcl -tclargs $REPO $B $USR $THREADS)"
( cd "$WORK" && "$VIVADO" -mode batch -nojournal -log "$B/build.log" \
  -source "$REPO/vivado/build_cseu_u12.tcl" -tclargs "$REPO" "$B" "$USR" "$THREADS" ) \
  > "$B/build.console.txt" 2>&1
rc=$?
grep -h '^BUILD' "$B/build.console.txt" > "$OUT/build/build_summary.txt" 2>/dev/null
grep -hE '^(CRITICAL WARNING|ERROR)' "$B/build.log" > "$OUT/build/build_log_critical.txt" 2>/dev/null
for f in build.console.txt util_impl.rpt util_impl_hier.rpt util_synth_hier.rpt timing_summary.rpt \
         drc.rpt methodology.rpt clock_interaction.rpt cdc.rpt region_check.txt \
         region_foreign_nets.txt region_iface_nets.txt; do
  [ -f "$B/$f" ] && cp "$B/$f" "$OUT/build/"
done
[ -f "$B/build.log" ] && gzip -c "$B/build.log" > "$OUT/build/build.log.gz"
grep -h '^REGION_CHECK' "$B/build.console.txt" > "$OUT/build/region_check_summary.txt" 2>/dev/null
# u_dut row and its iteration children of the hierarchical utilization (resource table of the paper)
[ -f "$OUT/build/util_impl_hier.rpt" ] && awk '/\| *u_dut / || /\| *u_cordic / || /gen_iter\[[0-9]+\]\.u_iter/' \
    "$OUT/build/util_impl_hier.rpt" > "$OUT/build/util_dut_hier_extract.txt"
step "2 build rc=$rc: $(grep -v -e region_check -e '^BUILD impl' "$OUT/build/build_summary.txt" 2>/dev/null | tr '\n' ';')"
grep -q '^BUILD done ok' "$OUT/build/build_summary.txt" || finish FAIL "build did not finish"

# 3 artifact hashes; binaries stay in the host build directory
( cd "$B" && sha256sum ${TOP}.bit ${TOP}.ebd ${TOP}.ebc ${TOP}_routed.dcp ) > "$OUT/build/artifacts.sha256" 2>&1
arc=$?
echo "$B" > "$OUT/build/artifacts_path.txt"
step "3 artifacts rc=$arc: $(awk '{ printf "%s %s.. ", $2, substr($1, 1, 16) }' "$OUT/build/artifacts.sha256" 2>/dev/null)"
[ $arc -eq 0 ] || finish FAIL "bit/ebd/ebc/dcp missing"

# 4 G2 criteria = the build3 rules (campaigns/20261109-lab-build3/task/run_build3.sh steps 5 and 6) with
#   dut_iter_hier 12 instead of 13: timing, no CRITICAL WARNING in build.log, post-synthesis constraints applied
#   (pb_harness / pb_uart cells, MMCM site, one cdc_max_delay line), region keys.  dut_pips_outside_grid and the
#   iface_* keys are recorded only, as in build3.  Any failure stops; reports are kept.
rv() { awk -v k="$1" '$1 == "REGION_CHECK" && $2 == k { print $3 }' "$OUT/build/region_check_summary.txt"; }
WNS=$(awk '$2 == "wns" { print $3 }' "$OUT/build/build_summary.txt")
WHS=$(awk '$2 == "wns" { print $5 }' "$OUT/build/build_summary.txt")
NCRIT=$(grep -c '^CRITICAL WARNING' "$OUT/build/build_log_critical.txt" 2>/dev/null); NCRIT=${NCRIT:-0}
PBC=$(awk '$2 == "impl" && $3 == "pb_harness_cells" { print $4 }' "$OUT/build/build_summary.txt")
PBU=$(awk '$2 == "impl" && $3 == "pb_uart_cells" { print $4 }' "$OUT/build/build_summary.txt")
MMCM=$(awk '$2 == "impl" && $3 == "mmcm" { print $5 }' "$OUT/build/build_summary.txt")
CDC=$(grep -c '^BUILD impl cdc_max_delay' "$OUT/build/build_summary.txt")
BAD=""
awk -v a="$WNS" -v b="$WHS" 'BEGIN{exit !(a!="" && b!="" && a+0>=0 && b+0>=0)}' || BAD="$BAD timing(wns=$WNS,whs=$WHS)"
[ "$NCRIT" = 0 ] || BAD="$BAD critical_warnings=$NCRIT(want 0; see build/build_log_critical.txt)"
{ [ -n "$PBC" ] && [ "$PBC" -gt 0 ] && [ -n "$PBU" ] && [ "$PBU" -gt 0 ] && [ "$MMCM" = MMCME2_ADV_X0Y3 ] && [ "$CDC" -eq 1 ]; } 2>/dev/null \
    || BAD="$BAD post_synthesis_constraints(pb_harness=$PBC,pb_uart=$PBU,mmcm=$MMCM,cdc_lines=$CDC)"
for kv in dut_srl:0 dut_lutram:0 dut_dsp:0 dut_bram:0 dut_cells_off_grid:0 shared_cell_columns:0 \
          dut_iter_hier:12 foreign_pips_in_dut_columns:0 foreign_pips_unique:0 foreign_nets:0; do
  k=${kv%%:*}; v=${kv#*:}; got=$(rv "$k")
  [ "$got" = "$v" ] || BAD="$BAD $k=$got(want $v)"
done
grep -q '^BUILD region_check ok' "$OUT/build/build_summary.txt" || BAD="$BAD region_check_not_ok"
step "4 wns $WNS whs $WHS critical_warnings $NCRIT pb_harness_cells ${PBC:-none} pb_uart_cells ${PBU:-none} mmcm ${MMCM:-none} cdc_lines $CDC dut_primitives $(rv dut_primitives) dut_columns $(rv dut_columns) [$(rv dut_column_list)] dut_pips_outside_grid $(rv dut_pips_outside_grid) iface_nets $(rv iface_nets) criteria_bad:${BAD:- none}"
[ -z "$BAD" ] || finish FAIL "$BAD"
finish ok

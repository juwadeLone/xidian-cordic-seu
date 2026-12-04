# Tc2-D diagnostic build result — rounding ownership corrected

## Verdict

PASS after a checker correction.  No rebuild was performed after the correction; the final comparison
used the same two routed checkpoints.  The initial comparison failure is preserved in `compare/tc2d_routed_cmp.txt`
and `steps.log` and was caused by the checker wrongly requiring every observation-boundary driver to be a register.
In Tc2, boundary 13 is combinational rounding output by design: `o_sin` is driven inside `u_round`, and `valid`
is driven by the boundary-12 domain voter.  The corrected comparison is in `compare/corrected_tc2d_routed_cmp.txt`.

## Gates

- core diagnostic simulation: `TB_TC2D DONE PASS`
- end-to-end harness simulation: PASS; PING magic `CSET`, iterations 12, latency 14; outputs `29008+4114`
- final routed timing: WNS `+0.014 ns`, WHS `+0.075 ns` (PASS)
- voters: boundaries 0..12 each 3, terminal voter 1; iteration hierarchies 36
- observer: 581 observer cells, 0 outside observer columns, 0 diagnostic foreign cells
- forbidden resources in DUT: SRL/LUTRAM/DSP/BRAM all 0
- true cross-domain nets/pips 0; foreign nets/pips 0
- `u_dut`: 4271 LUT, 2041 FF (includes observer logic)
- rounding ownership: `pb_tmr_vot` has 1 terminal-voter hierarchy cell, 13 output registers,
  2 constant cells, 0 unexpected cells; each domain `u_round` has 59 implemented cells; no terminal-voter
  input driver is shared across ports
- routed cell comparison against clean Tc2r: 6392/6392 data-path cells match; missing 0, extra 0, INIT mismatch 0
- observer inputs: 1974 live drivers, 462 constant inputs, 0 unconnected, 0 bad drivers
- unique parent names of intentional voter-input cross-domain nets: Tc2 1935, Tc2-D 1935, exact set match

## Route critical warning

```text
CRITICAL WARNING: [Route 35-39] The design did not meet timing requirements. Please run report_timing_summary for detailed reports.
```

Final timing is governed by the final timing report and is positive.

## Essential bits

`cseu_tc2d_top.ebd`: payload words 2350068, essential ones 2704080.

## Artifacts (not committed)

Host path: `/home/xdu/l/cordic_seu_work/20261126-tc-tc2dr/build/`

- bit `c3c311cd93b85163b46bb27487c792359ccd497761c55684ba0bf444d5e7217c`
- ebd `2e1ca0e05693ce89b63b8e924ac1d26b7a7623dd6d3bb3aa292b8dda3b68b766`
- ebc `4f7b9cb1ab7592df418f2ddb00517c03ddb2430f34aa73af27ac65e4bc6d5825`
- routed dcp `6c50c0ee5a6723a95f657d10051a0a3a092d3bb40db915faf35594c48558b3eb`

## Source note

The build runner started at source commit `2d90094bcb48341920530dbd69e09177e6e81377`.  Later commits changed
host/census/analysis scripts and the comparison checker only; no Tc2-D RTL or constraint source changed after the build.

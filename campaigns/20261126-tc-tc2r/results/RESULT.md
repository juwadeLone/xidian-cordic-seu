# Tc2r clean-build result — rounding ownership corrected

## Verdict

PASS.  This is the replacement clean Tc2 build required before census.  The original
`20261126-tc-tc2` build is retained unchanged and is not an injection reference.

## Gates

- functional simulation: `TB_TMR12 DONE PASS`
- fault simulation: `TB_TMR12_FAULT DONE PASS`
- final routed timing: WNS `+0.069 ns`, WHS `+0.071 ns` (PASS)
- voters: boundaries 0..12 each 3, terminal voter 1; iteration hierarchies 36
- forbidden resources in DUT: SRL/LUTRAM/DSP/BRAM all 0
- unintended sharing/crossing: true cross-domain nets/pips 0; domain/voter escapes 0; foreign nets/pips 0
- intentional voter-input cross-domain nets are implementation fanout evidence, not a violation:
  9615 net lines / 416003 pip lines in the region scan.  (The parent-net unique set is the comparison
  object used for Tc2-D.)
- `u_dut`: 3802 LUT, 1948 FF
- rounding ownership: `pb_tmr_vot` has 1 terminal-voter hierarchy cell, 13 output registers,
  2 constant cells and 0 unexpected cells; each `gen_dom[d].u_round` has 59 implemented cells
  (equal across domains); 39 terminal-voter input driver cells, 0 shared across ports.
- hierarchical utilization also shows each `gen_dom[d].u_round` as 41 LUT (the rounding checker
  counts all implemented leaf cells, hence 59 cells per instance).

## Route critical warning

The route pass emitted the following critical warning verbatim; final timing is governed by the
final timing report above and is positive:

```text
CRITICAL WARNING: [Route 35-39] The design did not meet timing requirements. Please run report_timing_summary for detailed reports.
```

## Essential-bit popcount (read-only)

`cseu_tc2_top.ebd`: payload words 2350068, essential ones 2318969.

## Artifacts (not committed)

Host path: `/home/xdu/l/cordic_seu_work/20261126-tc-tc2r/build/`

- bit `115d7fff4f119c8665e8ea749268d5506e2c002afb2d10bd0e9ed506c739cfda`
- ebd `d1366b7ad1f9c47a47fd5cda216badd03b68911860a7cf356a9789443903bb88`
- ebc `0db07eae733236ff0c55413e2237586efdf298885f45d25ffbf19ef15c38f50d`
- routed dcp `f2057b3814b63500b9a6e5c5e6d144794cb7d71d6402126468f682a326464414`

## Source

Built from the Tc2 RTL introduced at `98a939699bf2f9c9e2b8b90155465c4d83cb2d5e` on `tmr12-v0`.
Subsequent commits changed only diagnostic harness metadata, observation-mask provenance, census
scripts and diagnostic campaign infrastructure; no clean-Tc2 data-path source changed after this build.

All raw logs/reports are under `build/` and `sim/`; supplemental rounding evidence is under `compare/`.

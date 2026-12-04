# 20261126-tc-census — Tc2-D census, subclass split, X1Y6 exclusions

Source: `tmr12-v0` @ `24a9f13271111fc5474d74507a4a2da4834c04d6` (runner); analysis/target scripts later frozen at `de2fa792f9fd4da3ca1f944f024d28aaccf1f67b`.
Build inputs read-only: Tc2-D/Tc2dr DCP `6c50c0ee5a6723a95f657d10051a0a3a092d3bb40db915faf35594c48558b3eb`, EBD `2e1ca0e05693ce89b63b8e924ac1d26b7a7623dd6d3bb3aa292b8dda3b68b766`, EBC `4f7b9cb1ab7592df418f2ddb00517c03ddb2430f34aa73af27ac65e4bc6d5825`. No board, no programming, no injection.

## Gates

- census dump: ok; 61 DUT columns; `dut_cells_off_grid 0`, `dut_cells_outside_region 0`.
- observer pip loads: `nets 2620 mixed 1977 obs_only_nets 0 obs_driven_nets 643 pips_only 21211 pips_driven 36085 dangling 0 noload 258`.
- census: `essential_bits_dut_columns 924536`; offline rerun byte-identical; census bits content SHA-256 `3d0aa28226082698901550c64712b312536066b32313572e0a3e21d6ab9e4e45`.
- selfcheck: G1 pip-bit agreement 1.0 (rows and distinct pips), G2 LUT exact agreement; see `census/selfcheck.json`.
- split: `dev 462808 H1 230961 H2 230767`; seed label `cordic_seu split tc2d v1|`.
- `gen_dom[d].u_round` bits carry `.round` subclasses and iteration/stage key 12.
- X1Y6 constant-net exclusions: 778 distinct bits; other objects only POWER/GROUND; analyzer ok.

## Frozen hashes

- split gzip SHA-256 `05e932d0978b8b0d7a6c51c5b86e0909c4b2cba03496010b70a0901c7eecf6f2`
- split uncompressed-content SHA-256 `588354e4cce3588110c6cf1426ac36e16ef4bd5290feb41173b688fc534f2451`
- exclusion SHA-256 `bce6ad871c4a6874f70a9505ed65d1791bb224ac9796f47c7bc711b36b7ed137`
- phase-A target list SHA-256 `2f2e54f50383305b36f4886fb258e499454b5037766e01f72edaad8ea3ae90fa`

The split gzip is 63,541,109 bytes and is not committed under the 50 MB rule. Host copy: `/home/xdu/l/cordic_seu_work/20261126-tc-census-r2/split/subclass_bits.tsv.gz`; see `split/subclass_bits_host_copy.txt`.

## Development record

The first runner start failed before producing census data because the DUT-column extraction field was wrong (`prep_fail_steps.log`). A second run completed census/split but stopped at `subclass_gate` because the runner grep expected `SUBCLASS_TMR` while the analyzer correctly prints `SUBCLASS_TMRD`; evidence preserved in `fail2_steps.log` and `fail2/subclass_console.txt`. The runner was corrected and the full census was rerun cleanly in `/home/xdu/l/cordic_seu_work/20261126-tc-census-r2` at the fixed runner commit above. Results hygiene: zero files over 50 MB.

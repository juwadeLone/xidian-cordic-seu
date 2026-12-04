# CORDIC SEU fault-injection artifact

This repository contains the RTL, host-side injection software, bit-accurate models, campaign scripts, condensed per-shot/per-trial records, and implementation reports for the three 12/13-bit CORDIC kernels used in the accompanying experiments:

- **RSR v4P v4** (`cordic_sin_rsr_v4p_v4`), the recovering/shielded kernel;
- **partitioned TMR Tc2** (`cordic_sin_tmr12_tc2`), including the diagnostic observer variant used for injection;
- **unprotected 12-stage baseline** (`cordic_sin_u12`).

The implementation target is a Xilinx **XC7K325T-2FFG900** FPGA.  The builds were produced with **Vivado 2018.3** in non-project batch mode.

## Repository layout

```text
analysis/                    RSR recovery-rule reproduction script and reference outputs
host/                        fault-injection, health-check, protocol, and test-double Python code
model/                       bit-accurate CORDIC model and golden output tables
rsr_v4p/                     RSR v4P v4 kernel, board top, host scripts, model, and vectors
rtl/                         kernel RTL, partitioned-TMR variants, test shell, and board tops
scripts/                     campaign runner scripts extracted from the original run definitions
sim/                         focused RTL/harness simulations for the published kernels
vivado/                      build scripts, XDC constraints, implementation constraints, region checks
campaigns/                   condensed records and implementation/power reports, by campaign
MANIFEST.sha256              SHA-256 and size of every file in this repository
```

Only condensed one-row-per-shot or one-row-per-trial tables and JSONL records are included.  Raw per-shot output payloads, bitstreams, checkpoints, Xilinx generated IP output, logs, and other regenerable build artifacts are not included.

## Kernel-to-source and data mapping

| kernel / use | important source files | bitstream source commit | USR_ACCESS | data and reports |
|---|---|---:|---:|---|
| RSR v4P v4 injection | `rsr_v4p/rtl/cordic_sin_rsr_v4p_v4.sv`, `rsr_v4p/board_v4/rtl/cseu_rsr_top_v4p_v4.sv`, `rtl/harness_rsr/` | `52c18354e6ce0f07b49991d9800183de4804f26b` on `rsr-v0` | `c5e94004` | `campaigns/20261130-lab-rsr-v4p4/results/` |
| partitioned TMR injection | `rtl/tmr/cordic_sin_tmr12_tc2_diag.sv`, `rtl/tmr/cordic_sin_tc2d.sv`, `rtl/top/cseu_tc2d_top.sv` | `2d90094bcb48341920530dbd69e09177e6e81377` on `tmr12-v0` | `c5e90007` | `campaigns/20261126-tc-a/`, `20261126-tc-b/`, `20261126-tc-census/` |
| partitioned TMR resource table | `rtl/tmr/cordic_sin_tmr12_tc2.sv`, `rtl/top/cseu_tc2_top.sv` | `98a939699bf2f9c9e2b8b90155465c4d83cb2d5e` on `tmr12-v0` | `c5e90006` | `campaigns/20261126-tc-tc2r/results/` |
| unprotected 12-stage injection | `rtl/dut/cordic_sin_u12.sv`, `rtl/dut/cordic_sin_pipe.sv`, `rtl/top/cseu_u12_top.sv` | `37954db7f80f5da82bb06929240786f2fd4bb9b5` | `c5ec0001` | `campaigns/20261202-u12-a/`, `20261202-u12-census/`, `20261202-u12-build/` |
| power reports | routed checkpoints derived from the above builds | see the per-campaign report metadata | not applicable | `campaigns/20261201-lab-power-v4tc2/`, `campaigns/20261202-u12-power/` |

The diagnostic Tc2-D design is the partitioned-TMR injection design: it contains a read-only observation structure.  The resource table uses the separate clean Tc2 build without that observer.  The two build scripts are `vivado/build_cseu_tc2d.tcl` and `vivado/build_cseu_tmr12.tcl` (variant `tc2`), respectively.  The shared TMR data-path source files are byte-identical between the two source commits; the observer-specific files are the `*_diag.sv`, `cordic_sin_tc2d.sv`, `cordic_tc2_obs_live.vh`, and `cseu_tc2d_top.sv` files.

The RSR board build script originally referenced the implementation constraint file at the RSR archival commit.  That exact version is preserved as `vivado/cseu_impl_rsr_52c18354e.tcl`; the canonical `vivado/cseu_impl.tcl` is the version used by the TMR and unprotected builds.

## Result-file provenance

Condensed records and reports were copied byte-for-byte from these immutable result commits:

- RSR and TMR records: `d68dfcddf0f9ad620520d9353dbe53cf7dcc0086`;
- unprotected-baseline records: `b5419293d3a2103d02487104c3ed89fbf21c88c1`;
- power records: `f24d6303bffe762127fb4d1f3ca5e0ad5a09d1d9`.

`MANIFEST.sha256` lists the size and SHA-256 of every file in this repository.  The RSR recovery-rule script additionally checks the SHA-256 of its four principal inputs before applying the rule.

## UDP/Ethernet portion of the test shell

The UDP/RGMII transmit portion of the board test shell originates from Microphase Technology.  Those vendor RTL files are **not included** in this repository.  In particular, the build and simulation scripts refer to seven missing files under `third_party/microphase/net/` that define `udp_eth_tx`, `udp_eth_tx_gen_udp_frame`, `udp_eth_tx_cal_check_sum`, `eth_tx_crc`, `gmii_to_rgmii`, `udp_tx_engine`, and `FWFT_sync_fifo`.  To rebuild a bitstream, the user must provide interface-compatible UDP/RGMII transmit modules separately.  The kernel logic, SEM interface, UART path, injection control, and non-vendor harness logic are included here.

## Campaign records

### RSR v4P v4

The principal RSR inputs are:

- `campaigns/20261130-lab-rsr-v4p4/results/paper_data_20261130/item2_phase_a_final/shots.jsonl.gz` — one JSON object per phase-A injection, with the injected target, run-A/run-B output statistics, data-path events, alarm state, health checks, and the clause-(ii) record label;
- `.../v4ps_classes.tsv` — one row per phase-A shot, derived from the JSONL record;
- `.../census/targets_5000/v4p_v4_scout_5000.tsv` and `v4p_v4_census_groups.json` — target table and census grouping;
- `.../phase_b_800_final/pairs/phase_b_pool.tsv`, `phase_b_pairs.tsv`, `phase_b_steps.tsv`, `phase_b_meta.json` — phase-B pairing inputs;
- `.../phase_b_800_final/run/trials.jsonl.gz` and `v4p4b_trials.tsv` — one record/row per injected pair.

Important table fields are:

- `shot`/`trial`/`pair`: injection or pair identifier;
- `sem_n`: ordinal in the SEM injection sequence;
- `group`, `class`, `subclass`, `iter`, `stage`, `frame`, `la`, `wd`, `bit`: census grouping and bit location of the injected configuration bit;
- `label`: record label under the bit-exact final-output criterion (`N`, `T`, `A`, `F_alarm`, `F_silent`, or `U`);
- `wrong_A`, `wrong_B`, `diff_golden`, `max_abs_lsb`, `f_gt32`: output-error measures;
- `alarm_B`, `alarm_why`, `mask_B`, `roving_B`: RSR alarm and recovery state;
- `pre_ok`, `post_ok`, `repair_clean`, `hang`, `reprogram`, `u_reason`: health, repair, and uncounted-shot evidence;
- `out_sha256`: digest of the output stream retained by the original host-side records.

### Partitioned TMR and unprotected baseline

The single-shot TMR ledgers are `campaigns/20261126-tc-a/results/A1/report/shot_table.tsv` and `A2/report/shot_table.tsv`.  Pair ledgers are `campaigns/20261126-tc-b/results/B1/report/pair_table.tsv` and `B2/report/pair_table.tsv`.  The unprotected final merged ledger is `campaigns/20261202-u12-a/results/merged5000/shot_table.tsv`.

Common fields have the meanings listed above.  TMR-specific fields include `plane`, `map_bnd`, `flag_bnd`, `obs_cycles`, and observer-consistency columns.  Pair tables use the `r1_` and `r2_` prefixes for the first and second upset in a pair.  `outcome` is the pair outcome; `same_bnd` identifies same-boundary pairs.

## Reproducing the principal counts

Run:

```bash
python3 analysis/rsr_recovery_rule.py \
  campaigns/20261130-lab-rsr-v4p4/results /tmp/rsr-recovery-out
```

The final line must be:

```text
RSR_RECOVERY_RULE OK: q = 24 / 4,994, 797 pairs, u = 1.68 %
```

The three generated tables must be byte-identical to the reference tables in `analysis/out/`.  The script first verifies that its four compressed/tabular inputs are byte-identical to the archived lab copies.

`analysis/verify_paper_counts.py` performs the independent ledger counts for the three kernels and pair campaigns.

## Building and running

The original builds used Vivado 2018.3 batch mode.  The build scripts generate the Xilinx SEM 4.1 IP in memory with injection enabled, correction enabled, repair correction, no classification, no validation, pin injection shim, no retrieval shim, and a 100 MHz clock.  Generated SEM netlists and simulation models are intentionally absent.

These scripts are archival evidence of the exact build flow.  They are not turnkey out of the box because the vendor UDP/RGMII transmit files are absent.  Campaign runner scripts under `scripts/campaigns/` document the host-side invocation order and arguments.  They assume a compatible board, the SEM/UART/UDP shell described above, and the user-supplied UDP/RGMII modules.

No license file is included yet; the authors will decide on a license separately.

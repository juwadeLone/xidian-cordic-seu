# CORDIC SEU fault-injection artifact

This repository contains the RTL, host-side fault-injection software, bit-accurate models, campaign scripts, condensed per-shot/per-trial records, and implementation/power reports for all six unrolled 12-bit CORDIC configurations evaluated in the accompanying article:

- **CR** (Circular, rotation),
- **CV** (Circular, vectoring),
- **LR** (Linear, rotation),
- **LV** (Linear, vectoring),
- **HR** (Hyperbolic, rotation),
- **HV** (Hyperbolic, vectoring).

For each configuration, three kernels are implemented and evaluated on a Xilinx **XC7K325T-2FFG900** FPGA with **Vivado 2018.3** in non-project batch mode:

- **RSR** (roving-stage redundancy, 13 physical stages, `R_MAX = 2`),
- **stage-level partitioned TMR** (12 stages with triplicated stage-boundary voters, including the diagnostic observer variant used for injection and the clean variant used for resource/power reporting),
- **unprotected 12-stage baseline**.

## Repository layout

```text
analysis/                    independent reproduction and verification scripts for all six configurations
host/                        CR fault-injection, health-check, protocol, and test-double Python code
mapping/                     CR census/mapping support
model/                       CR bit-accurate CORDIC model and golden output tables
rsr_v4p/                     CR RSR v4P v4 kernel, board top, host scripts, model, and vectors
rsr_modes/                   six-configuration parameterized RTL (RSR, partitioned TMR, unprotected),
                             bit-accurate models, simulations, OOC scripts, and board host/mapping/power/Vivado flow
rtl/                         CR unprotected/TMR kernel RTL, test shell, and board tops
scripts/                     CR campaign runner scripts extracted from the original run definitions
sim/                         focused RTL/harness simulations for the CR kernels
vivado/                      CR build scripts, XDC constraints, implementation constraints, region checks
campaigns/                   condensed records and implementation/power reports for all six configurations
FILE_LIST.tsv                path, byte size, and SHA-256 of every tracked file
MANIFEST.sha256              SHA-256 checksums for verification with sha256sum -c
VERIFICATION.md              automated provenance, exclusion, vendor, and integrity check summary
```

Only condensed one-row-per-shot or one-row-per-trial tables and JSONL records are included.  Raw per-shot output payloads (including `sparse_diffs.jsonl.gz`), bitstreams, checkpoints, Xilinx generated IP output, logs, and other regenerable build artifacts are not included.

## Kernel-to-source and data mapping

### Circular rotation (CR)

| kernel / use | important source files | bitstream source commit | USR_ACCESS | data and reports |
|---|---|---:|---:|---|
| RSR v4P v4 injection | `rsr_v4p/rtl/cordic_sin_rsr_v4p_v4.sv`, `rsr_v4p/board_v4/rtl/cseu_rsr_top_v4p_v4.sv`, `rtl/harness_rsr/` | `52c18354e6ce0f07b49991d9800183de4804f26b` | `c5e94004` | `campaigns/20261130-lab-rsr-v4p4/results/` |
| partitioned TMR injection | `rtl/tmr/cordic_sin_tmr12_tc2_diag.sv`, `rtl/tmr/cordic_sin_tc2d.sv`, `rtl/top/cseu_tc2d_top.sv` | `2d90094bcb48341920530dbd69e09177e6e81377` | `c5e90007` | `campaigns/20261126-tc-a/`, `20261126-tc-b/`, `20261126-tc-census/` |
| partitioned TMR resource table | `rtl/tmr/cordic_sin_tmr12_tc2.sv`, `rtl/top/cseu_tc2_top.sv` | `98a939699bf2f9c9e2b8b90155465c4d83cb2d5e` | `c5e90006` | `campaigns/20261126-tc-tc2r/results/` |
| unprotected 12-stage injection | `rtl/dut/cordic_sin_u12.sv`, `rtl/dut/cordic_sin_pipe.sv`, `rtl/top/cseu_u12_top.sv` | `37954db7f80f5da82bb06929240786f2fd4bb9b5` | `c5ec0001` | `campaigns/20261202-u12-a/`, `20261202-u12-census/`, `20261202-u12-build/` |
| CR power reports | routed checkpoints derived from the above builds | see per-campaign metadata | not applicable | `campaigns/20261201-lab-power-v4tc2/`, `campaigns/20261202-u12-power/` |

### Circular vectoring (CV), linear (LR, LV), and hyperbolic (HR, HV)

All five configurations share the parameterized RTL under `rsr_modes/` (`rsr_modes/rtl/cordic_rsr_modes.sv`, `rsr_modes/rtl/cordic_unprot_modes.sv`, `rsr_modes/tmr/cordic_tmr_modes.sv`, `rsr_modes/board/rtl/`, `rsr_modes/board/vivado/build_modes.tcl`, `rsr_modes/board/host/`, `rsr_modes/board/power/`), archived from `74cac44ebb8d46fb917e21fd0435fd509f984b6f`.

| config | USR_ACCESS (Unp / TMR-D / RSR) | board campaign records and reports | notes |
|---|---|---|---|
| **CV** | `c5f10101` / `c5f102d1` / `c5f10401` | `campaigns/20261207-lab-cv-board/results/` | reviewed rescore JSON under `campaigns/20261207-lab-hv-board/results_fix2/rescore/` |
| **LR** | `c5f20101` / `c5f202d1` / `c5f20401` | `campaigns/20261207-lab-lr-board/results/` | reviewed rescore JSON under `campaigns/20261207-lab-hv-board/results_fix2/rescore/` |
| **LV** | `c5f30101` / `c5f302d1` / `c5f30401` | `campaigns/20261207-lab-lv-board/results/` | reviewed rescore JSON under `campaigns/20261207-lab-hv-board/results_fix2/rescore/` |
| **HR** | `c5f40101` / `c5f402d1` / `c5f40401` | `campaigns/20261207-lab-hr-board/results/` | stepped-stimulus power report in `campaigns/20261207-lab-hv-board/results_fix2/hr_s2_power/` |
| **HV** | `c5f50101` / `c5f502d2` / `c5f50401` | `campaigns/20261207-lab-hv-board/results/`, `results_fix/tmrd_new/`, `campaigns/20261208-lab-hv-rsr-rerun/results/` | rebuilt TMR in `results_fix/tmrd_new/`; RSR phase-A rerun in `20261208-lab-hv-rsr-rerun/` |
| **All 6 (model accuracy)** | not applicable | `campaigns/20261205-lab-rsr-modes/results/P1/accuracy_console.txt` | bit-exact worst-case errors for 13, 12, 11, and 10 active stages |

The diagnostic TMR-D designs are the partitioned-TMR injection builds containing a read-only observation structure.  The resource and power tables use the separate clean TMR builds without that observer.

The CR RSR board build script originally referenced the implementation constraint file at the RSR archival commit; that exact version is preserved as `vivado/cseu_impl_rsr_52c18354e.tcl`, while `vivado/cseu_impl.tcl` is used by the CR TMR and unprotected builds.

## Result-file provenance

Condensed records and reports were copied byte-for-byte from these immutable result commits:

- CR RSR and TMR records: `d68dfcddf0f9ad620520d9353dbe53cf7dcc0086`;
- CR unprotected-baseline records: `b5419293d3a2103d02487104c3ed89fbf21c88c1`;
- CR power records: `f24d6303bffe762127fb4d1f3ca5e0ad5a09d1d9`;
- Six-configuration bit-exact model accuracy (`P1`): `8d066dde50fb6ba7984491d43b0c90f8f52583b1`;
- CV, LR, LV, HR, HV board campaigns, rescore, power, and HV RSR rerun: `3f19c78396ee6b9e18c98060ca4fbec1e9412b5d`;
- Six-configuration parameterized RTL/host/power/Vivado code (`rsr_modes/`): `74cac44ebb8d46fb917e21fd0435fd509f984b6f`.

`MANIFEST.sha256` and `FILE_LIST.tsv` list the SHA-256 (and byte size) of every file in this repository.

## UDP/Ethernet portion of the test shell

The UDP/RGMII transmit portion of the board test shell originates from Microphase Technology.  Those vendor RTL files are **not included** in this repository.  In particular, the build and simulation scripts refer to seven missing files under `third_party/microphase/net/` that define `udp_eth_tx`, `udp_eth_tx_gen_udp_frame`, `udp_eth_tx_cal_check_sum`, `eth_tx_crc`, `gmii_to_rgmii`, `udp_tx_engine`, and `FWFT_sync_fifo`.  To rebuild a bitstream, the user must provide interface-compatible UDP/RGMII transmit modules separately.  The kernel logic, SEM interface, UART path, injection control, and non-vendor harness logic are included here.

## Campaign records

### Single-upset and two-upset ledgers

- **CR**:
  - RSR phase A/B: `campaigns/20261130-lab-rsr-v4p4/results/paper_data_20261130/item2_phase_a_final/shots.jsonl.gz` and `phase_b_800_final/run/trials.jsonl.gz` (plus tabular summaries and census files).
  - Partitioned TMR phase A/B: `campaigns/20261126-tc-a/results/A{1,2}/report/shot_table.tsv` and `campaigns/20261126-tc-b/results/B{1,2}/report/pair_table.tsv`.
  - Unprotected baseline phase A: `campaigns/20261202-u12-a/results/merged5000/shot_table.tsv`.
- **CV, LR, LV, HR, HV**:
  - Phase A (5,000 single upsets per kernel): `campaigns/20261207-lab-<mode>-board/results/phase_a_{unp,tmrd,rsr}/shots.jsonl.gz` (for HV: TMR-D is in `results_fix/tmrd_new/phase_a/shots.jsonl.gz`; RSR rerun is in `campaigns/20261208-lab-hv-rsr-rerun/results/phase_a/shots.jsonl.gz`).
  - Phase B (800 pairs per kernel): `campaigns/20261207-lab-<mode>-board/results/phase_b_{tmrd,rsr}/{trials.jsonl.gz,phase_b_pairs.tsv,phase_b_pairs_meta.json}` (for HV TMR-D: `results_fix/tmrd_new/phase_b/`).
  - Whole-board routed reports (`util_dut.rpt`, `util_impl.rpt`, `util_impl_hier.rpt`, `timing_summary.rpt`, `drc.rpt`, `region_check.txt`), census (`census/*/census_summary.json`, `targets_5000.tsv`), SAIF power (`power_saif/power_summary.json`), and reviewed statistics JSON (`campaigns/20261207-lab-hv-board/results_fix2/rescore/`).

Important table/JSONL fields include:

- `shot` / `trial` / `pair`: injection or pair identifier;
- `sem_n`: ordinal in the SEM injection sequence;
- `group`, `class`, `subclass`, `iter`, `stage`, `frame`, `la`, `wd`, `bit`: census grouping and bit location of the injected configuration bit;
- `label` / `final_label`: shot verdict (`N`, `T`, `A`, `F_alarm`, `F_silent`, or `U` for RSR; `N`, `T`, `F`, or `U` for TMR; `N`, `F`, or `U` for unprotected);
- `wrong_A`, `wrong_B`, `wrong_legal`, `tail_maxerr`, `max_abs_lsb`: output-error measures;
- `alarm_B`, `alarm_why`, `mask_B`, `roving_B`, `events`: RSR alarm, eviction/rollback, and recovery state;
- `pre_ok`, `post_ok`, `repair_clean`, `hang`, `reprogram`, `u_reason`: health, repair, and uncounted-shot evidence;
- `out_sha256`: digest of the output stream retained by the original host-side records.

## Reproducing the principal counts across all six configurations

Run the unified six-configuration verification script:

```bash
python3 analysis/verify_six_configs.py
```

The final line must be:

```text
SIX_CONFIGS_VERIFY OK: all 6 configurations (CR, CV, LR, LV, HR, HV) verified against paper tables
```

You can also run the standalone CR scripts directly:

```bash
python3 analysis/rsr_recovery_rule.py \
  campaigns/20261130-lab-rsr-v4p4/results /tmp/rsr-recovery-out
python3 analysis/verify_paper_counts.py
```

Their final lines must be:

```text
RSR_RECOVERY_RULE OK: q = 24 / 4,994, 797 pairs, u = 1.68 %
PAPER_COUNTS OK: TMR 1 / 4,993 and 800 pairs; unprotected 964 / 4,986
```

To verify file integrity across the entire repository:

```bash
sha256sum -c MANIFEST.sha256
```

## Building and running

The original builds used Vivado 2018.3 batch mode.  The build scripts generate the Xilinx SEM 4.1 IP in memory with injection enabled, correction enabled, repair correction, no classification, no validation, pin injection shim, no retrieval shim, and a 100 MHz clock.  Generated SEM netlists and simulation models are intentionally absent.

These scripts are archival evidence of the exact build flow.  They are not turnkey out of the box because the vendor UDP/RGMII transmit files are absent.  Campaign runner scripts under `scripts/campaigns/` and `rsr_modes/board/host/` document the host-side invocation order and arguments.  They assume a compatible board, the SEM/UART/UDP shell described above, and user-supplied UDP/RGMII modules.

No license file is included yet; the authors will decide on a license separately.

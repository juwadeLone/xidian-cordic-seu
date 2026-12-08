# Task 20261207-lab-hv-board: HV Mode Full Board-Level Pilot Results (Paper-Aligned)

## 1. Scope, Environment & Provenance

- **Objective**: End-to-end board-level validation of Hyperbolic Vectoring (HV) CORDIC across Unprotected (`Unp-HV`), Partitioned TMR with voter trimming (`TMR-HV`, `TRIM=1`, diagnostic `TMR-HV-D`), and Roving Stage Redundancy (`RSR-HV`), strictly aligned with the CR paper (`manuscript.pdf` Table II–V, Fig. 10–12).
- **Code branch / commit**: `modes-board-hv` @ `e358b9f7dd78e3f91c66120683bf5f9297a9dd8a` (branched from `origin/rsr-v0` @ `60533ef69`, pinned six-mode kernels `23a00bca0`).
- **Toolchain & board**: Vivado 2018.3, XC7K325T-2FFG900 (KC705, DNA `048752044e16854`), 100 MHz, UART `/dev/ttyACM0`, UDP `enp4s0`, **volatile JTAG programming only** (flash untouched).
- **Stimulus**: Valid-domain HV vectors only (all **21,036** vectors covered 100%; OOR vectors excluded from board injection); 29,008 valid / 30,178 slots for Unp & TMR-D (`lat=14`), 29,016 valid / 30,186 slots for RSR (`lat=15`), matching CR sample counts and gapped-valid cadence. Dual-output error metric: `max(|dq0|, |dq1|)`.
- **UTC window**: 2026-12-06T17:20:58Z (setup) → 2026-12-07T00:26:36Z (RSR Phase B complete).

## 2. RTL / xsim Verification (Evidence Layer: RTL Simulation)

- `sim/tb_modes_harness.sv` (xsim 2018.3): **7/7 checks PASS, 0 errors** (`sim/xsim_hv_tail.log`):
  - `Unp-HV` m=1 (29,008/29,008) & m=3 (4,096/4,096) bit-exact vs `REF[12]`;
  - `TMR-HV-D` healthy (29,008/29,008, `obs_flags=0, obs_dis=0, obs_obs=29008`) + fault-injected `dom0 stage 4` (0 mismatches, `obs_flags[5]=1, obs_dis=1003`);
  - `RSR-HV` `rsr_en=0` (29,016 vs `REF[13]`), `rsr_en=1` (29,016 vs `REF[12]`), and fault-injected `stage 5` (evicted `o_mask=0x20`, Run B tail 8,192 bit-exact vs `REF[11]`).

## 3. Table II & III: Implementation, Region Checks, SAIF Power & Census (Evidence Layer: Routed + Post-Route Funcsim SAIF + G4 Census)

| Architecture | USR_ACCESS | LUT | FF | WNS (ns) | WHS (ns) | DSP/BRAM/SRL/LUTRAM | SAIF Power (mW, S1/S2/Mean) | Functional E-bits $N_{\text{pop}}$ |
|---|---|---:|---:|---:|---:|---|---:|---:|
| **Unp-HV** | `c5f50101` | 685 | 688 | +1.122 | +0.051 | 0/0/0/0 | 15.50 / 17.36 / **16.43** | **94,150** |
| **TMR-HV (`TRIM=1`, clean)** | `c5f50201` | 4,072 | 2,014 | +0.128 | +0.073 | 0/0/0/0 | 278.47 / 319.15 / **298.81** | — |
| **TMR-HV-D (diag)** | `c5f502d1` | 4,569 | 2,107 | +0.117 | +0.066 | 0/0/0/0 | — | **763,254** |
| **RSR-HV** | `c5f50401` | 2,764 | 1,117 | +0.477 | +0.063 | 0/0/0/0 | 58.24 / 64.21 / **61.22** | **479,503** |

- **Added-overhead ratios (RSR / TMR vs Unp)**: **0.614× LUT**, **0.324× FF**, **0.159× SAIF Power** (total power ratio 0.205×; E-bit ratio 0.628×).
- **RSR-HV Table III breakdown**: 13 stages `g_st[0..12]` 1,976 LUT / 894 FF; `u_ctrl` 320 / 100; 3× `g_out` 249 / 75; top fold/cmp/sel/vote 219 / 48.
- **Region / equivalence / xdomain checks**:
  - All 4 builds: `foreign_pips_in_dut_columns = 0`, `shared_cell_columns = 0`, `dut_cells_off_grid = 0`, 0 DRC errors.
  - `tmrd_routed_compare`: **6,847 / 6,847** non-`u_obs` `u_dut/*` primitives & LUT INITs identical between clean `TMR-HV` and `TMR-HV-D` (0 diffs).
  - `xdomain_modes`: **0 / 6,042** cross-domain voter input bits across all 40 voters of `TMR-HV-D`.
  - Documented audit notes: (A) `RSR-HV` stage `J=12` (`NST-1`) uses post-FF `sq_out_o` by RTL design (stages 0..11 have 0 shared q-to-sq paths, matching `RSR-v4P v4`); (B) `TMR-HV`/`TMR-HV-D` have 2 shared primary-input control broadcast nets (`launch = ce & i_valid` and `r0c_ce = ce & ~rst`) synthesized into 2 LUT2s across the 3 domains' `r0c` inputs — not datapath cross-domain wiring (`xdomain = 0`).

## 4. Table IV: Single-Upset Board Measurements (5,000 Shots Each; Evidence Layer: Board-Measured)

- **Health checks**: All 3 bitstreams PASS (`UDP == UART` byte-equal on full run; Unp/TMR `29,008/29,008` + `m=3` `4,096/4,096`; RSR `H_en0 29,016/29,016 REF[13]` + `H_en1 29,016/29,016 REF[12]`).

| Architecture | Valid | U | N | T | A | $F_{\text{alarm}}$ | $F_{\text{silent}}$ | F | $q$ (95% Wilson CI) | $\sigma = q N_{\text{pop}}$ |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---|---:|
| **Unp-HV** | 4,988 | 12 | 3,885 | — | — | — | 1,103 | **1,103** | **22.113%** `[20.983%, 23.286%]` | **20,819.5** |
| **TMR-HV-D** | 4,994 | 6 | 4,141 | 853 | — | — | 0 | **0** | **0.000%** `[0.000%, 0.077%]` | **0.0** |
| **RSR-HV** | 4,995 | 5 | 3,431 | 1,432 | 110 | 9 | 13 | **22** | **0.440%** `[0.291%, 0.666%]` | **2,111.9** |

- **RSR-HV Clause (i)+(ii) audit**: Raw Clause (ii) only = 13 failures (5 `F_silent`, 8 `F_alarm`); applying Clause (i) (`WIN=17` enabled clocks after last action `{1,4,5,6}`) reclassifies **9** late-mismatch shots (8× `T->F_silent`, 1× `A->F_alarm`; 6 with Run A `n_out < 29,016` valid drops and 3 `ctrl` late mismatches at +543 clocks after eviction) to failure, giving final **22 / 4,995 = 0.440%** (9.86× cross-section reduction vs Unp-HV).

## 5. Table V: Two-Upset Board Measurements (800 Stratified Pairs Each; 10,000-Rep Stratified Bootstrap 95% CI)

- **Unp-HV (analytic)**: $u = 1 - (1 - q)^2 =$ **39.34%** `[37.56%, 41.15%]`.
- **TMR-HV-D** (800/800 judged, `U=0`, `r1_flags_eq_a=800/800=100%`):
  - $\hat{p} =$ **0.01865%** `[0.01336%, 0.02470%]`, $u =$ **0.01865%** `[0.01336%, 0.02470%]`.
  - Cells: `X-TT` **45/350** (12.86%, `w=0.001450`, `F>32=24`); `X-TN` 0/50, `C-TT` 0/50, `V` 0/100, `D-TT` 0/100, `D-TN` 0/100, `NN` 0/50.
- **RSR-HV** (800/800 judged, `U=0`, 0 dropped by Clause i, **283 recovered after 2 evictions**):
  - $\hat{p} =$ **0.4490%** `[0.2519%, 0.6793%]`, $u =$ **1.3240%** `[0.9174%, 1.7511%]`.
  - Cells: `AA` 0/25 (7×2-evict), `AT` **16/90** (17.78%, `w=0.012746`, 31×2-evict), `AN` 1/65 (1.54%, 17×2-evict), `TT-near` 1/140 (0.71%, 110×2-evict), `TT-far` 4/130 (3.08%, 115×2-evict), `TN` 0/175 (3×2-evict), `NN` 0/175.

## 6. Fig. 10–12 Highlights

- **Fig. 10 (RSR-HV 22 failures by group)**: `ctrl` 7, `fold` 5, `stage_byp` 4, `stage_reg` 3, `cmp` 2, `rb` 1 (`output` 0, `stage_add` 0, `stage_sig` 0).
- **Fig. 11 (RSR-HV recovery transient, n=1,426 evicted T shots)**: median eviction latency **63.1 µs** (6,313 clocks, P90 = 117.9 µs); median paused clocks **1,940** (effective throughput **93.7%**).
- **Fig. 12(b) (Tolerance curve vs `REF[12]`)**: at `E = 0 / 1 / 2 / 32 / 1024 LSB`: Unp-HV `22.11% / 17.20% / 15.56% / 8.80% / 1.28%`, TMR-HV-D `0.00% / 0.00% / 0.00% / 0.00% / 0.00%`, RSR-HV `31.25% / 2.86% / 2.64% / 2.64% / 2.64%` (all 1,432 evicted T shots stay within ≤2 LSB of `REF[12]`).

## 7. Script Fixes & Anomalies Recorded Honestly

1. `modes_tmrd_targets.py` regex fixed (`gen_votm?` for `gen_votm[1..11].g_vmt.u_vot`) BEFORE any board injection, reclassifying 1,441 voter bits out of `fold` so `targets_5000.tsv` has `voter=1,556, fold=134`.
2. `modes_health.py` / `modes_inject_*` / `modes_board_lib.py`: fixed `ping["usr_access"]` string formatting, hex `summary["crc"]` parsing, `RsrBoardV31` class name, `st["nevents"]` key, and standalone `tmr_stat` import before running the corresponding board campaigns.
3. All U shots (Unp: 12, TMR-D: 6, RSR: 5; Phase B: 0) triggered automatic volatile JTAG reload and are preserved raw in the JSONL ledgers without altering denominators.

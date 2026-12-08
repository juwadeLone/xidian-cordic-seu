# results_fix2 — TASK_fix2 repair result package

- `utc_start`: 2026-12-08T02:15:24Z (first fix-series commit `917d0970c`; preparation/inspection immediately preceded it in the same session)
- `utc_end_packaging`: 2026-12-08T03:26:58Z
- package path: `campaigns/20261207-lab-hv-board/results_fix2/`
- immutable inputs: the pre-existing contents of original `results/`, `results_fix/`, CV/LR/LV/HR campaign directories, and all injection ledgers were not modified.  Only the new sibling directory `results_fix2/` is added under the HV campaign.
- note: the commit hash of this package cannot be embedded in itself; verify it with `git ls-remote origin lab` / `git log` after push.

---

# TASK_fix2 final result report

Scope: F8b–F8h repair work plus the F8i `results_fix2/` packaging requested on 2026-12-08.  Original injection ledgers and the pre-existing contents of campaign result directories were not modified.

## 1. Final code state (F8b)

Final `modes-board-hv` commit: `3ea4e741a0d1b9a96d1bdd22887eef7997629a88` (`Use pre-rule-X labels for recovery-transient sampling`), pushed to `origin/modes-board-hv`.

Commit sequence since the pre-fix checkpoint:
- `917d0970c` — rule X; CR recovery sampling; TMR tolerance by max_abs_lsb; phase-B step-0 U; clause-(i) constants verification record
- `205f5de10` — harden RSR repair health confirmation; preserve BoardError target classes
- `254142e49` — fix RSR region-check output FF accounting
- `07d1ed41c` — commit reproducible run_paper_stats.py driver
- `51d057c21` — read RSR tail statistics over first n_valid words
- `93ac0de5f` — parameterize S2 step in power stimulus bench
- `a88a4b4b6` — include rule-X run-count details in reclassification records
- `3ea4e741a` — use pre-rule-X labels for recovery-transient sampling / exact reclassification baseline

Mechanical changes covered: environment-variable path indirection; pinned external proto (`PROTO-PIN.txt`); stronger SEM-idle/repair health criteria; shared full-image `rsr_health`; exact `u_step` handling; RSR tail statistical window; S2-step parameterization; region-check accounting; rule-X metadata.  `python3 -m py_compile` passed for edited Python files.

## 2. F8c offline rescoring

Full old/new tables: `fix2/rescore/compare_{cv,lr,lv,hr,hv}.md`; per-shot rule-X lists: `fix2/rescore/reclass_*.md`; machine-readable summary: `fix2/rescore/rescore_summary.json`.  HV augmented inputs and hashes are under `fix2/rescore/hv_inputs/`.

### RSR q / phase-B p̂ / u / recovery transient

| mode | q old→new | p̂ old→new | u old→new | recovery n/p50 old→new | rule-X final-verdict changes |
|---|---|---|---|---|---|
| CV | 0.321737% → 0.341846% | 0.378447% → 0.378372% | 1.018455% → 1.058313% | 953/5389 → 968/5436 | rsrcva_00557 |
| LR | 0.541625% → 0.541625% | 0.678652% → 0.678652% | 1.751637% → 1.751637% | 836/6158 → 856/6197 | none |
| LV | 0.360794% → 0.360794% | 0.413328% → 0.413328% | 1.130637% → 1.130637% | 686/5182 → 701/5401 | none |
| HR | 0.340886% → 0.340886% | 0.586241% → 0.586241% | 1.262862% → 1.262862% | 910/6296 → 923/6298 | none |
| HV | 0.260626% → 0.260626% | 0.373714% → 0.373714% | 0.892340% → 0.892340% | 1426/6306 → 1534/6306 | none |

Only `rsrcva_00557` is a true final-verdict rule-X flip.  `rsrcva_00102` also violates the output-count rule but was already `F_silent` under the pre-rule-X Clause-(i) late test, so it is not counted as a rule-X reclassification.

### TMR-D key tolerance points (count/rate)

| mode | q old→new | E=1 old→new | E=32 old→new | E=512 old→new | E=1024 old→new |
|---|---|---|---|---|---|
| CV | 0.040056% → 0.040056% | 2 / 0.040056% → 2 / 0.040056% | 2 / 0.040056% → 2 / 0.040056% | 1 / 0.020028% → 0 / 0.000000% | 1 / 0.020028% → 0 / 0.000000% |
| LR | 0.020028% → 0.020028% | 1 / 0.020028% → 1 / 0.020028% | 0 / 0.000000% → 0 / 0.000000% | 0 / 0.000000% → 0 / 0.000000% | 0 / 0.000000% → 0 / 0.000000% |
| LV | 0.000000% → 0.000000% | 0 / 0.000000% → 0 / 0.000000% | 0 / 0.000000% → 0 / 0.000000% | 0 / 0.000000% → 0 / 0.000000% | 0 / 0.000000% → 0 / 0.000000% |
| HR | 0.020008% → 0.020008% | 1 / 0.020008% → 1 / 0.020008% | 0 / 0.000000% → 0 / 0.000000% | 0 / 0.000000% → 0 / 0.000000% | 0 / 0.000000% → 0 / 0.000000% |
| HV | 0.020040% → 0.020040% | 1 / 0.020040% → 1 / 0.020040% | 1 / 0.020040% → 1 / 0.020040% | 0 / 0.000000% → 0 / 0.000000% | 0 / 0.000000% → 0 / 0.000000% |

The only high-threshold TMR-D change found is CV: the proto-CRC-only failure no longer counts as infinite error at E=512/1024 under the `max_abs_lsb` rule.  q/p̂/u are unchanged because this is scoring/tolerance repair, not a verdict reclassification.

## 3. F8d HR S2 power rerun

DCP SHA-256 precheck: PASS for all three existing HR routed checkpoints (`fix2/hr_s2_power/dcp_sha256_check.txt`).  Rerun used `S2_STEP=17`; every testbench ended `PWRTB RESULT ok` with zero output errors.  Full output: `fix2/hr_s2_power/power_saif/report/summary.txt`.

| kernel | original S2 (+1 LSB) mW | new CR S2 (+17 mod 4096) mW |
|---|---:|---:|
| Unp | 5.143 | 9.473 |
| TMR clean | 49.179 | 138.005 |
| RSR | 17.676 | 34.228 |

| ratio | original S2 | new CR S2 |
|---|---:|---:|
| rsr/tmr | 0.359 | 0.248 |
| rsr/unp | 3.437 | 3.613 |
| tmr/unp | 9.562 | 14.568 |
| added(rsr)/added(tmr) | 0.285 | 0.193 |

Consequence: with the CR +17 S2 stimulus, S2 no longer inflates the added-power ratio above S1; S1 remains 0.158 and the D188 max(S1,S2) value becomes 0.193 rather than 0.285.

## 4. F8e LV reshoots

Bitstream: `work/LV/build_tmrd/cseu_tmrd_modes_top.bit`, SHA-256 `5e3020032439798fa0c596139d655e0b91037dbc600d338a89e1dd8d1a205050`, matching the delivered artifact hash.  Volatile JTAG programming/health passed (`HEALTH tmrd LV PASS`).  Original ledgers untouched; outputs in `fix2/lv_reshoot/`.

| run | outcome/label | flags | wrong words | max_abs_lsb | repair confirmation |
|---|---|---|---:|---:|---|
| pair tmrlvb_433 | FAIL | r1 0040, r2 00c0 | 3,489 | 512 | yes (`repair_clean=True`, `post_ok=True`) |
| single tmrlva_04246 | T | 0040 | 0 | 0 | yes |
| single tmrlva_00549 | N | 0000 | 0 | 0 | yes |

The pair reproduces the original behavior exactly, including first-run flags equal to the phase-A single (`r1_flags_eq_a=1`), second injection failure, 3,489 wrong words, `max_abs_lsb=512`, and repair confirmation.  The two singles remain T and N, respectively.

## 5. F8f population constant-net report

See `fix2/popconst/popconst_report.md` and per-mode TSVs.  Direct e358b9f7d→84321ae0e classifier comparison on exact census rows:

| mode | bits excluded from injectable planes | old class | rows refined but staying in population |
|---|---:|---|---:|
| CV | 0 | — | 13,514 |
| LR | 5,816 | all `shared.routing.mixed` | 1,680 |
| LV | 0 | — | 8,138 |
| HR | 7,776 | all `shared.routing.mixed` | 2,228 |
| HV | 0 | — | 12,074 |

In LR/HR all excluded rows become `board.routing.ctrl_io` because no real non-constant DUT object remains.  Populations were not changed.

## 6. F8g records/artifacts/positive control

`fix2/deliver/` now contains a non-destructive provenance package: existing SOURCE/COMMANDS/RESULT/ARTIFACTS records copied from `origin/lab`, full-TMR xdomain reports for clean TMR and TMR-D for all five modes, TMR-D routed comparisons, and `source_vs_runcopy_sha256.tsv` per mode.

Positive control: ran `xdomain_full_tmr.tcl` on the original HV clean-TMR DCP SHA-256 `3849e28c96a25967946ccd0d5c9574f3d13477139bda9d851c63fc278b0dcb8b`.  Result: exactly 2 cross-domain nets, namely `u_dut/gen_dom[0].g_r0t.vf` and `u_dut/gen_dom[2].g_r0t.r0c__0` (`fix2/positive_xdomain_hv_tmr_clean/xdomain_full_tmr.txt`).  The nonzero exit code 1 is the expected positive-control failure indication.

Caveat: HV’s run-copy comparison is exact (43/43 tracked files match).  For CV/LR/LV/HR the single shared mutable run-copy no longer matches every execution-era commit (13 matches, 32 diffs, 4 missing in each comparison).  This is evidence of the original provenance weakness, not a new mutation made by fix2; exact per-file details are in the TSVs.

## 7. F8h census explanation

`fix2/census_notes.md` gives the evidence-based explanation.  Key points: LR/HR X1Y6 hit counts are only 30 because most constant rows were already removed by the corrected hierarchical-constant classifier; adding the reclassified shared bits back gives LR shared 1,793+5,816=7,609 and HR shared 2,488+7,776=10,264, in the same broad scale as CV/LV/HV.  Thus the small shared planes and low X1Y6 hits have a common classification cause, not a missing census region.


## 8. 对既有 RESULT 措辞的更正（记录更正；原目录不可变）

本节只更正记录和解释，不修改任何原有 `results/`、`results_fix/` 或战役目录。证据来自原始账本、时序报告和本次重跑。

1. **HR TMR-D 阶段 B 的 `r1_flags_eq_a`。** 原 HR RESULT 写 `800/800`，账本实际为 **799/800**。唯一不等的是 `tmrhrb_708`：其第一发对应 phase-A `tmrhra_04821`（SEM `C001ED545B`，原 flags `0020`），阶段 B r1 实录 flags 为 `0000`，`r1_flags_eq_a=0`；其余 799 次相等。
2. **HV 补做 RESULT 的挂死敏感性口径。** 文中 **0.400%** 是 HV 审查的 7 发挂死口径。按实验室自己的 `work/hv_fix/rescore_cr/hv_rescore_cr.json` / 本次 `fix2/rescore/hv_rsr_stats_x.json`，完整口径为 **0.440%**：`n_hang=9`，其中 7 发输出不足、2 发无 RUN 应答超时，`q_with_hang=0.004402641584950971`。
3. **各模式 RSR “hang” 的组成。** “hang”不是单纯的输出不足，还包括无 RUN 应答超时；修复未确认导致的 U 不属于 `n_hang`。本次逐账本核定如下：

   | mode | n_hang | 输出不足 | 无 RUN 应答超时 | 其他 | final U（含非 hang） |
   |---|---:|---:|---:|---:|---:|
   | CV | 22 | 15 | 7 | 0 | 27 |
   | LR | 13 | 12 | 1 | 0 | 15 |
   | LV | 7 | 4 | 3 | 0 | 11 |
   | HR | 12 | 10 | 2 | 0 | 13 |
   | HV | 9 | 7 | 2 | 0 | 12 |

   超时发为：CV `rsrcva_00346/00627/02243/02348/02882/03721/04576`；LR `rsrlra_01432`；LV `rsrlva_02650/04031/04304`；HR `rsrhra_00651/04020`；HV `rsrhva_00675/00727`。
4. **三个 TMR-D 诊断构建的薄 WNS。** 三者为 CV-D **+0.004 ns**、HR-D **+0.090 ns**、HV-D **+0.091 ns**，均满足约束但裕量很薄。最差路径的目的地都在观察器寄存器 `u_dut/u_obs/ev_r_reg[13]/D`，不是数据通路寄存器；源分别为 `gen_dom[2].gen_st[11]` 的 `q_z/q_y/q_x` 边界寄存器。该事实应如实写入结果解释，不能表述成数据通路时序裕量。
5. **HR S2 “与 CR 一致”的原文更正。** 原 HR RESULT 称 HR 向量逐行 1-LSB 步进“与 CR 一致”，该表述错误：CR 的 S2 是码值每样本 **+17 mod 4096**。本次 HR +17 重跑已经取代原结论；原 1-LSB S2 added ratio 0.285 是近静止激励造成的，不应再与 CR 比较。新 CR-S2 added ratio 为 **0.193**（S1 为 0.158，D188 max 为 0.193）。

## 9. Problems, deviations, and unresolved items

- HV stimulus metadata caveat: `work/stim/HV/hv_meta.json` SHA-256 `31a104df8d4e5c635805c5394779df79689e2d20d3a907afbef76bad539fbd06` differs from the original `cbc7846779020e4daeb368aa5268bea1dce22ead9288b7f51798fc575075698b`; the work copy contains needed `D_full`/`D_tail`.  Structural dimensions agree; the mismatch is documented rather than hidden.
- `openocd` was not installed in any standard path on the lab host.  The board work therefore used the existing repository volatile-JTAG programming path (`program_k7_volatile.tcl` through the health flow).  It is SRAM-only and did not touch configuration flash, but it is a tooling deviation from the literal openocd wording.
- The source/run-copy comparison for CV–HR cannot reconstruct a single exact tree because the original workflow reused one mutable run copy while the execution commit advanced.  The exact mismatch matrices are preserved; no original records were edited.
- F8i packaging is represented by the `results_fix2/` tree assembled from this report; the commit that contains that tree is the lab-branch evidence of publication.  No pre-existing results directory was modified.
- No stop-condition data corruption was found in the completed repair runs; all power TBs and LV post-run health/repair checks passed.

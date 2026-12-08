# Task 20261207-lab-hv-board (): HV 补做 & 12 三模 OOC 重建（对齐 TASK_fix.md）

> 注：原 `results/`（`1686584b5`）保持不动；原 HV 三模结果（含 2 条跨域控制 LUT）已被本次 `results_fix/` 中基于 §3.4 修正内核的重建与复测结果取代，原 HV 三模数据不再进论文。

## 1. 12 个三模 OOC 构建 + 全网跨域检查（证据层：OOC Routed）

源码：`modes-board-hv @ ac06624ba`（含 §3.4 控制逻辑修改，数据通路/投票器/裁位表未动）。**12/12 全部 `FULL_XDOMAIN_NETS = 0`**（明细见 `ooc_12/p5_table.tsv` 与 `ooc_12/xdomain/`）：

| Build | LUT | FF | WNS (ns) | WHS (ns) | FULL_XDOMAIN_NETS |
|---|---:|---:|---:|---:|---:|
| TT-CR | 3,676 | 1,871 | +4.930 | +0.101 | **0** |
| TT-CV | 3,724 | 1,966 | +5.923 | +0.119 | **0** |
| TT-LR | 2,776 | 1,636 | +6.200 | +0.100 | **0** |
| TT-LV | 2,653 | 1,522 | +6.263 | +0.101 | **0** |
| TT-HR | 3,908 | 1,963 | +6.048 | +0.099 | **0** |
| TT-HV | 3,994 | 2,014 | +5.801 | +0.124 | **0** |
| TZ-CR | 3,921 | 2,044 | +5.245 | +0.100 | **0** |
| TZ-CV | 3,982 | 2,092 | +5.386 | +0.119 | **0** |
| TZ-LR | 3,322 | 2,125 | +6.080 | +0.088 | **0** |
| TZ-LV | 3,253 | 2,023 | +6.192 | +0.098 | **0** |
| TZ-HR | 4,043 | 2,077 | +5.972 | +0.101 | **0** |
| TZ-HV | 4,111 | 2,137 | +6.111 | +0.090 | **0** |

## 2. HV 原账本离线 CR 重判 + 5 靶重打实证（证据层：板级实测）

- **5 靶硬件重打（原 `RSR-HV c5f50401`，`rerun_5/`）**：
  - 单发 `rsrhva_00219` / `01348` / `04229`：3/3 实测 `wrong_legal = 0`（原 `wrong_nact = 262` 确为合法 `REF[11]` 中间输出），`clause_i = pass`，`final_label = T`。
  - 配对 `rsrhvb_157` / `293`（`TT-far`）：2/2 实测 `outcome = T`，`clause_i = pass`。
- **两套口径并列对照（与 `HV_review.md` §2 逐项逐位 100% 吻合，未为凑数改代码）**：

| 项 | 原 `results/` 口径 | 按 CR 规则重判（`rescore_cr/`） | 与审查 §2 对照 |
|---|---|---|---|
| Unp-HV：有效 / U / F，q | 4,988 / 12 / 1,103，22.113% | 相同（排除 `unused_lut_init = 2,368`） | 一致 |
| RSR-HV：有效 / U | 4,995 / 5 | **4,988 / 12**（含 7 发 HANG→U） | 一致 |
| RSR-HV：N / T / A / F_al / F_si | 3,431 / 1,432 / 110 / 9 / 13 | **3,431 / 1,434 / 110 / 8 / 5** | 一致 |
| RSR-HV：只因 (i) 改判 | 9 | **0** | 一致 |
| RSR-HV：q；σ = qN；含挂死敏感性 | 0.440%；2,112；— | **0.261%；1,250**；0.400% | 一致 |
| RSR-HV 阶段 B：TT-far；p̂；u；2 驱逐恢复(T) | 4/130；0.449%；1.324%；283 | **2/130；0.374%；0.892%；222** | 一致 |
| RSR-HV 吞吐（N 发众数 notready=1,921） | 93.7% | **93.8%** | 一致 |
| RSR-HV 容差曲线（E=1/2/3/32/1024, m≥E） | — | **31.01% / 0.44% / 0.16% / 0.12% / 0.06%** | 一致 |

## 3. 新 §3.4 内核 HV 三模重建、功耗、普查与板上重测（证据层：Routed + SAIF + 板级实测）

- **整板实现与零跨域门禁**：
  - `TMR-HV` 干净版（`c5f50202`）：`4,001 LUT / 2,014 FF`，WNS `+0.257 ns`，WHS `+0.067 ns`，**`FULL_XDOMAIN_NETS = 0`**，`tmr_cross_domain_nets = 0`，`foreign_pips = 0`，`DSP/BRAM/SRL/LUTRAM = 0`。
  - `TMR-HV-D` 诊断版（`c5f502d2`）：`4,493 LUT / 2,107 FF`（含 604 单元 `u_obs`），WNS `+0.091 ns`，WHS `+0.077 ns`，**`FULL_XDOMAIN_NETS = 0`**，`xdomain_modes = 0 / 6,042`，`tmrd_routed_compare` **3 阶段全通过**（`cells_ok 6773, missing/extra/mismatch 0, obs_in_ok 2064, obs_in_const 1, obs_in_bad 0`）。
- **HV SAIF 动态功耗（按 CR 命名分开报，D188）**：
  - **S1（伪随机）**：Unp `17.360 mW` / TMR `324.483 mW` / RSR `64.209 mW`，附加功耗比 `added(RSR)/added(TMR) = 0.153`。
  - **S2（步进）**：Unp `15.501 mW` / TMR `284.850 mW` / RSR `58.236 mW`，附加功耗比 `added(RSR)/added(TMR) = 0.159`（取较大者 **0.159**）。
- **新 `TMR-HV-D`（`c5f502d2`）普查与板上实测**（全映像修复后健康检查 + SEM 空闲/essential 核查 + 0.35 s 静默窗口 + 稀疏错字保存）：
  - 有效人口：`N_pop = 744,435`（排除 `tmr_diag=158,737`、`board=47,462`、`x1y6_const=778`；0 未识别对象）。
  - **健康检查**：`HEALTH tmrd HV PASS usr=c5f502d2 n_valid=29008 ok=True`（`UDP == UART`）。
  - **阶段 A（5,000 发单错，0.67 s/发）**：`N = 4,150`, `T = 839`, **`F = 1`**（`tmrhva_02790`，命中终端共享投票器 `tmr_vot.lut_init.voter`, `max_abs_lsb=128`）, `U = 10`（全为 `repair_unclean` 自动易失重编程恢复），有效 `4,990` 发 → **`q = 0.0200%`**（`σ = 149.2`）。
  - **阶段 B（800 对分层双错，U = 0，`r1_flags_eq_a = 800/800 = 100%`）**：`X-TT` **55/350 (15.71%)**，其余 6 格（`X-TN/C-TT/V/D-TT/D-TN/NN`）全为 0/450 → **`p̂ = 0.02207%`** `[0.01644%, 0.02851%]`，**`u = 0.06214%`** `[0.01773%, 0.14604%]`。

## 4. 自有脚本修正记录（按 TASK_fix.md §5）

1. `build_modes.tcl:46`（`cbfb6d27d`）：删除覆盖 `argv[7]` 的多余 `set refexp ""`；
2. `run_power_modes.sh`（`ba35aa834`）：修正模型向量文件名大写（`${MU}_vectors.txt`）并动态探测可选 `lopt` 引脚；
3. `tmrd_routed_compare.tcl` & `power_modes.tcl`（`3dd4ac778`）：Phase 3 白名单补入 `cand[d][0]` 对应的本域 `g_v12*.u_vot/*`，`power_modes.tcl` 将 `lopt`/`clk_repN_alias` 设为可选（0..1，§3.4 修复已消除 TMR 上的 `lopt`）；
4. `modes_tmrd_targets.py` & `sim_saif.tcl` / `run_power_modes.sh`（`84321ae0e`）：`PRE_RE` 兼容 `g_r0t.r0c*` 点号路径、`*/<const0>` 归 `const`（其余仍严格报错），并兼容 `xelab -generic` 的 `tb(...)` SAIF 作用域命名。

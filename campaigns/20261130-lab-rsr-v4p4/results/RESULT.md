# RESULT — 20261130-lab-rsr-v4p4（RSR v4P v4 代码与实验记录归档，阶段 A 进行中）

## 这份结果是什么、不是什么

这是仓库外快速迭代工作区 `/home/xdu/JuWade_research/cordic_error/rsr_v4p/` 的**归档快照**，应作者要求推送，供作者在家中主机检查。**它不是按任务卡执行的受控实验**：没有任务卡、没有事前审查、没有冻结手续；归档本身不改数据、不改代码。代码（逐字节副本）在 `rsr-v0` 分支 `52c18354e` 的 `rsr_v4p/` 目录。

**阶段 A（5,000 发）在归档时仍在进行。** 本目录是其 2026-11-30T02:25:54Z（UTC）时刻的快照，之后的数据不在这里。

## 证据层级

除注明外全部为**板级实测**；`ooc/` 与 `build_reports/` 中的利用率/时序为**实现（routed）**；`sim_evidence/` 为 **RTL 仿真**。

## 对象与身份

- DUT：`cordic_sin_rsr_v4p_v4`（pre-FF 解耦签名 + 全链路扫查 + 输出 TMR，R_MAX=2）；RTL SHA-256 见 `SOURCE.txt`。
- 比特流 `cseu_rsr_top_v4p_v4.bit`：SHA-256 `02519f3f2f50137e0b6c1c5cce847f2cc72c6e7e73fb38e60685e234671cc14a`，USR_ACCESS `c5e94004`，留在主机 `/home/xdu/JuWade_research/cordic_error/rsr_v4p/board_v4/out_build/`（**.bit/.ebd/.ebc/.dcp 按规则不入库**，SHA-256 见 `env/build_outputs.sha256`）。
- 板：健康报告 FUSE_DNA `048752044e16854`——与 Sc-D 两轮的实验室板（`2A16872204AE1273`）、本机板（`3A179CFC20AB063B`）都不同的**第三块板**。
- 工具：Vivado 2018.3，xc7k325tffg900-2。主机为本目录编写时运行实验的同一台 Linux 主机。

## 构建与静态检查（实现，routed）

- 整板构建 2026-11-29 21:16–21:18（本地）：WNS **+1.641 ns**（sysclk 100 MHz 板级，含外壳），WHS +0.077 ns；`build_reports/`。
- 区域检查（`build_reports/region_check.txt.gz`）：DUT SRL/LUTRAM/DSP/BRAM 全 0；`v4_audit_pre_sq_q_ffs 120`、`v4_audit_pre_vq_q_ffs 12`（pre-FF 签名寄存器在）；13 个级层次、控制器、3 个输出 TMR lane 均在。
- 整板 DUT Slice LUT 2,657；OOC（`ooc/`，10 ns 重建层次）：**Slice LUT 2,641 / FF 1,060**。

## 阶段 A 快照（板级实测，进行中）

快照：`phase_a/shots_snapshot_2441lines.jsonl.gz`（SHA-256 `510bda326dd119d84f9d3d1cd4bab130e03a98912b6dca7499d711fd48c2b3ab`），2,441 行（含 start00 等非发行），最后完成发 `v4p4_02437`（2026-11-30T02:25:54Z）。每发含 SEM 注入/状态、两运行输出 SHA-256、错字数、标志、事件等完整记录。

归档时刻的累计账本（`phase_a/v4ps_summary.json`，n_done **2,420**，U=2 不入分母）：

| 标签 | 数 |
|---|---|
| N | 1,706 |
| T | 655 |
| A（报警，未致错） | 49 |
| F_alarm | 4 |
| F_silent | 4 |
| U | 2 |
| **F 合计 / 失效率（>0 LSB）** | **8 / 0.331%** |

2,000 发快照（`phase_a/snapshot_2000/`，运行方自评）：

- >0 LSB：8/1,998 = **0.400%** [0.203%, 0.788%]；>32 LSB：2/1,998 = 0.100%。
- 组间：lut_init 2/768、routing 5/1174、clb_ff_mux 1/52、carry4 0/6；`stage_reg` 0/281（v3 的 F_alarm 机理在 v4 目前为 0）。
- 运行方给出的检验：vs RSR v3.2 p=1.38e-11；vs Sc-D p=1.08e-07；vs v4P-v1 p=4.62e-08；与 v4P-v2 差异不显著（p=0.209）。注意：这些比较跨板、跨位池，口径未经审查。
- 异常记录：U=2（HANG 类，1 次重编程，见 `reprog_1.log`、`reprog_after_pilot.log`）；`post_health 1999/2000`。

## census 与靶点

`census/`：v4  routed 设计的位普查（`census_bits.tsv.gz` 7.0 MB）、`census_summary.json`、设备列、自检、原始 dump（gzip）；`targets/` 为 scout-2000 靶点表，`targets_5000/` 为阶段 A 5000 发靶点表（`v4p_v4_scout_5000.tsv`）。**注意：这套靶点/划分没有走仓库的冻结流程**，是否分层抽样、开发/留出如何处理需作者审查主机脚本 `rsr_v4p/board_v4/host/`（rsr-v0 `52c18354e`）。

## 健康检查

`health/`：2026-11-29T13:24:38Z 一次（`v4p4_health_0.json`）：健康运行 29,016 输出字、mismatch 0、UDP/UART 一致；模型对拍（pipe_empty、m 等）在记录内。

## RTL 仿真证据（sim_evidence/）

- v1、v1-slim、v2、v3 的 xsim 日志均在，逐版本 PASS（v2 含 8 个故障场景 T1–T8 全 PASS；v3 含 5 个机理场景 F1–F5 全 PASS）。
- ~~v4 的 RTL 仿真日志在归档时的工作区中不存在~~ **（已更正）**：v4 的 26 项 xsim 回归当时跑在 `/tmp/xsim_v4p_v4` 未归回工作区；作者补归后经独立核验证据链闭环（26/26 PASS、时间链先于比特流），见 `ADDENDUM_20261130_v4sim.md` 与 `sim_evidence/xsim_v4.log`。原表述保留在 git 历史 `35b1e3d7f`。

## 时间线（UTC）

| 时刻 | 事件 |
|---|---|
| 11-28 ~10:30 | v1 RTL/模型/仿真 |
| 11-29 00:05 | v2 参考模型定稿 |
| 11-29 13:16–13:18 | v4 整板构建 |
| 11-29 13:23–13:24 | census、健康检查 |
| 11-29 ~13:33 | 阶段 A 开始（pilot 后一次重编程） |
| 11-30 01:03（本地） | 2,000 发快照统计 |
| 11-30 02:25:54 | **本归档快照**（2,420 发完成） |
| — | 阶段 B（800 对）目录已建、脚本已备，尚未开始 |

## 未归档项（留在主机 `/home/xdu/JuWade_research/cordic_error/rsr_v4p/`）

- 构建产物 `.bit/.ebd/.ebc/.dcp`（SHA-256 见 `env/build_outputs.sha256`）、`hd_visual/`、ip/；
- v1/v2/v3 各代板子的 scout 记录（`board/out_scout*`、`board_v2/out_scout*`、`board_v3/out_scout_2000`，属早期版本，非本次 v4 对象，需要时可另行归档）；
- `v3_probe/` 的面积探针输出、xsim 工作目录（wdb）、`.Xil` 等可再生垃圾。

## 审查提示（归档者按：不是结论）

1. 整套数据无任务卡、无冻结、无审查，统计口径（A 标签在分母中的处理、U 的处理、跨板比较）未经核对；
2. v4 缺 RTL 仿真记录；
3. 靶点抽取与 Sc-D 战役的 census 体系是否兼容未核对；
4. 阶段 A 仍在进行，最终数据以跑完后重新归档为准。

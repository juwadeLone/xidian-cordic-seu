# RESULT 20261201-lab-power-v4tc2

无防护 C1、分区三模 Tc2、RSR v4 三个电路的功耗核验（步骤 A 无向量 + 步骤 B SAIF 估算）。
任务卡 `campaigns/20261201-lab-power-v4tc2/task/TASK.md`（rsr-v0 `87ab667a`，D183 交实验室）。

**末行：`PWR DONE FAIL step A unp did not finish (see A/unp)`**
—— 步骤 A 第一个电路（无防护 unp）在逐引脚设定时遇到认不出的引脚 **`lopt`**，
按卡 §3「引脚有多的、少的或认不出的，都停下」与 §5 停下，未做后续步骤。
保留全部记录，未重建、未改脚本/参数/激励、未换 .dcp。

## 环境

- Vivado v2018.3（64-bit）；Python 3.10.12（venv）；主机 `cmp`，32 核
- 窗口 2026-12-01T05:33:55Z → 05:34:07Z（~12 秒即触发停止）
- 三张输入 .dcp 全部在位，SHA-256 与卡 §1 一致：
  - unp `de13de5441110b38…`（`20261109-lab-build3/build/cseu_top_routed.dcp`）
  - tc2 `f2057b3814b63500…`（`20261126-tc-tc2r/build/cseu_tc2_top_routed.dcp`）
  - rsr `77f4512189690817…`（`JuWade_research/cordic_error/rsr_v4p/board_v4/out_build/cseu_rsr_top_v4p_v4_routed.dcp`，仓库外工作区，首轮环境检查核实一致）

## 步骤判定

| 步 | 结果 |
|---|---|
| 1 MANIFEST | rc=0，9/9 OK |
| 2 环境 | 已记录（Vivado/Python 版本、git、磁盘、核数、glbl.v） |
| 3 三张 .dcp | 全部存在且 SHA-256 一致 |
| 4 参考表 | `ref_12 22208d05…`、`ref_13 9aca9e5f…`，`ref_13 == c1_expected.hex` 逐字节相同：yes |
| 5 步骤 A unp | **`PWR STOP unknown_pin lopt`，Vivado 退出码 2，停** |
| 6 起 | 未执行 |

## 停止现场（`A/unp/`，照录）

- `open_checkpoint` 正常：`PWR design cseu_top dut_ref cordic_sin_c1 part xc7k325tffg900-2`，`PWR units mW`
- `pins.tsv` 已写出 15 行并全部识别归类：`ce`（const1）、`clk`（clock 未设）、`i_valid`（const1）、`i_phase[0..11]`（0.5/50% data）
- 随后遇到引脚 **`lopt`**：不在卡 §3 的引脚表内，工具报 `PWR STOP unknown_pin lopt; module none`，Vivado 退出
- vivado 控制台同时记录 `Power model is not available for u_dna / u_usr / u_frame_ecc`（INFO 级，打开检查点时的常规提示，与停止无关）

**照实的初步观察（不作结论）**：`lopt` 是 Vivado 逻辑优化在布线后网表中引入的工艺引脚；
卡 §3 的逐引脚枚举表（rst/ce/i_valid/i_phase/clk，RSR 另加五个）未覆盖它。
`pins.tsv` 中也没有出现 `rst` 行（枚举停在 lopt，或 rst 在该布线结果中已被优化吸收——未进一步定位）。
是否需要让枚举跳过/豁免优化工艺引脚，属于卡的规则变更，**写成建议交回，由规划与分析会话决定**。

## 已按规不做

不综合、不布线、不改设计、不写回 .dcp、不上板、不碰配置闪存、不改代码/参数/激励/窗口、
不重建、不换 .dcp。步骤 B、仿真、汇总均未启动；`B/`、`sim/`、`report/` 为空目录（脚本预建）。

## 交回清单

`RESULT.md`、`COMMANDS.txt`、`SOURCE.txt`、`steps.log`、`env/`（environment、check_manifest、
inputs）、`A/unp/`（pins.tsv、pwr_lines.txt、vivado_A.console.txt）、`MANIFEST.sha256`
（按卡 §6 在加入三件套后重新生成）。B/sim/report 空目录不入 MANIFEST。
主机上无遗留大文件（网表/SAIF 均未生成；`env/host_files.tsv` 未产生）。

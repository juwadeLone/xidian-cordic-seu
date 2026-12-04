# RESULT — 20261202-u12-power

任务：12 级无防护基线（电路 `unp12`）的功耗估算。源码工作树 `~/l/cordic_seu_wt/u12-power`，HEAD/任务提交 `5d602edb34008ad78c67e2f1ec4abb7fb2e70066`。输入检查点 `/home/xdu/l/cordic_seu_work/20261202-u12-build/build/cseu_u12_top_routed.dcp`，SHA-256 `9042194ec98af53895e00dde1ce35908a0ad83f46d4e10249f51064a65bb4d13`。

时间窗口（UTC）：2026-12-01T17:35:52Z → 2026-12-01T17:37:15Z。

**末行判定：`PWR DONE ok`。**证据层级：实现（routed）后 Vivado 2018.3 `report_power` 估算；S1/S2 的 SAIF 翻转率来自布线后功能网表仿真。本任务只读 `.dcp`，未综合、未实现、未写回 `.dcp`、未上板、未碰配置闪存、未推 `main`。

调度备注：本次功耗运行在前一份“健康检查与功耗”派发下启动并完成；完成后才收到连续注入序列派发。因其只读检查点且 `PWR DONE ok`，本结果照原样保留，未重跑。注入序列开始时本任务已无 Vivado 进程。

## 1. 环境、输入与第 0 步引脚查询

- Vivado `v2018.3 (64-bit)`；Python 3.10.12；主机 `cmp`，32 核。
- 任务材料 MANIFEST：10/10 OK。
- `.dcp` SHA-256 与 `inputs.txt` 相符。
- `ref_12` = `model/golden/tmr12_expected.hex`，SHA-256 前缀 `22208d0547259bbe`；`ref_13` = `model/golden/c1_expected.hex`，核对一致。

第 0 步 pin query：

```text
PQ pins in 17 out 13 other 1 pin_errors 0
PQ other_pin lopt dir IN
PQ done ok
```

唯一表外输入是 `lopt`；其 flat net 为 `phy_rst_b_o_OBUF`，唯一叶驱动为 `por_cnt_reg[15]/Q`。未出现 `PQ missing_expected`。因此按任务卡判定 **`PWR_LOPT=1`**，并按 `const1_not_rst` 处理。

`lopt` 保持为 1 的记录共 3 行：

```text
PWR A lopt_kept_at_1 u_dut/lopt
PWR B1 lopt_kept_at_1 u_dut/lopt
PWR B2 lopt_kept_at_1 u_dut/lopt
```

步骤 A 的 `pins.tsv` 行：

```text
lopt	lopt	0	phy_rst_b_o_OBUF	1.0	0.0	const1_not_rst
```

`B/unp12/S1/saif_unmatched.txt` 与 `B/unp12/S2/saif_unmatched.txt` 均不含 `u_dut/lopt`。

## 2. 步骤结果

- 步骤 A：`PWR A done ok`；`pins_ok ce=1 clk=1 i_phase=12 i_valid=1 lopt=1 rst=1`；`zeroed_nets 3422`；网表模块 `cordic_sin_u12`。
- 网表检查：顶层模块 `cordic_sin_u12` 中 `lopt` 输入声明 1 次，符合 `PWR_LOPT=1`。
- 编译：rc=0。
- S1/S2 网表仿真：均 `PWRTB RESULT ok`，均有 SAIF。
- 步骤 B：`PWR B done ok`；B1/B2 `dut_signal_net_segments 3422`、`dut_flat_nets 2157`、两份报告均完成。
- 解析：rc=0，`missing u_dut numbers: none`。
- SAIF：S1/S2 gzip 均入库（均小于 20 MB）；host-only 日志 4 件只记录路径、大小和 SHA-256。
- 结果目录约 9.3 MB，无超过 50 MB 文件。

## 3. 功耗数（mW）

| case | u_dut power | signals | slice logic | clocks | clock-related remainder | confidence |
|---|---:|---:|---:|---:|---:|---|
| A（显式引脚设置，内部无向量） | 18.300 | 17.129 | 16.747 | 2.995 | 2.296 | Medium |
| S1（SAIF） | 15.006 | 16.309 | 14.526 | 2.995 | 2.296 | Medium |
| S2（SAIF） | 11.091 | 13.482 | 12.244 | 2.995 | 2.296 | Medium |

`report/summary.txt` 中的比值行为 `-`，因为本卡只包含 `unp12`；与 tc2/RSR 的比值由分析会话用既有 run2 数据计算。

## 4. SAIF 匹配与测试台计数

- 全设计 matched：`19% (2166/11511)`。
- `u_dut` 扁平网匹配：`100.417%`（matched_n `2166`，`dut_flat_nets 2157`）。
- confidence：Medium。

测试台两组均通过：

| seq | result | launched_all | outputs_all | errors_all | launched_win | outputs_win | errors_win | notready_win | pending_end |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| S1 | ok | 30200 | 30187 | 0 | 28000 | 28000 | 0 | 0 | 13 |
| S2 | ok | 30200 | 30187 | 0 | 28000 | 28000 | 0 | 0 | 13 |

SAIF 文件（原始 SAIF 留在主机，gzip 已入库）：

```text
unp12	S1	/home/xdu/l/cordic_seu_work/20261202-u12-power/sim/unp12/unp12_S1.saif	440759	96270389fa868d23d804fb49d25755870d425a087493acd38406ec77d22be9e8	gz 40352	pushed
unp12	S2	/home/xdu/l/cordic_seu_work/20261202-u12-power/sim/unp12/unp12_S2.saif	438873	22b7d950ef253b1e6e2a3a5e9fb238e67aa79fe28ed124afc62e1a3ff0cb01f0	gz 38417	pushed
```

## 5. 异常与停止条件

无异常；未触发任务卡第 4 节停止条件。未改代码、未改参数、未重新构建、未重跑凑通过。

## 6. 文件说明

- 实际命令：`COMMANDS.txt`
- 源状态：`SOURCE.txt`
- 环境：`env/`
- 第 0 步引脚查询：`pinq/`
- 步骤 A：`A/unp12/`
- 步骤 B：`B/unp12/`
- 仿真与 SAIF：`sim/`
- 汇总：`report/power_summary.tsv`、`report/tb_summary.tsv`、`report/summary.txt`
- 步骤账本：`steps.log`
- 运行控制台：`console.log`
- 结果清单：`MANIFEST.sha256`

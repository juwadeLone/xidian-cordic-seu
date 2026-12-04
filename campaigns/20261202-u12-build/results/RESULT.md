# RESULT — 20261202-u12-build

任务：12 级无防护基线的 RTL 门槛 G1 与布线后构建 G2。源码工作树为 `~/l/cordic_seu_wt/u12-build`，HEAD/任务提交 `37954db7f80f5da82bb06929240786f2fd4bb9b5`；USR_ACCESS `c5ec0001`；构建目录 `~/l/cordic_seu_work/20261202-u12-build/`（保留未删）。

时间窗口（UTC）：2026-12-01T16:58:39Z → 2026-12-01T17:01:22Z。任务材料清单核对先于运行完成，34/34 项哈希核对成功。

**末行判定：`U12_BUILD DONE ok`。**证据层级：G1 为 Vivado 2018.3 xsim RTL 仿真；G2 为 Vivado 2018.3 实现（routed）结果。未做普查，未上板，未编程，未注入，未碰配置闪存，未推 `main`。

## 1. 环境

- Vivado：`/tools/Xilinx/Vivado/2018.3/bin/vivado`，`Vivado v2018.3 (64-bit)`，SW Build 2405991。
- Python：3.10.12。
- 主机：`cmp`，Ubuntu 22.04.5 LTS（见构建报告头）；`nproc 32`，脚本 threads 24。
- Git HEAD：`37954db7f80f5da82bb06929240786f2fd4bb9b5`。

## 2. G1：常数检查与 RTL 仿真

`U12_CONSTANTS ok`：u12、Tc2 单份、Python spec 三方的 `ITER=12`、`XY_W=19`、`Z_W=18`、`OUT_W=12`、`ROUND_SHIFT=6`、`X0=19'h136c3` 与 ATAN 常数一致。

`TB_U12 DONE PASS`：

- ce 模式 0：`n=28882 of 28882 mismatch=0 latency_err=0 count_err=0 codes=4096 of 4096`
- ce 模式 1：`n=28882 of 28882 mismatch=0 latency_err=0 count_err=0 codes=4096 of 4096`
- ce 模式 2：`n=28882 of 28882 mismatch=0 latency_err=0 count_err=0 codes=4096 of 4096`

G1 覆盖判据满足：3 种 ce 模式均覆盖 4096/4096 个相位码。

## 3. 布线后构建与 G2 判定

构建脚本返回 0；`BUILD done ok`，`BUILD region_check ok`。

`build/build_summary.txt` 关键行：

```text
BUILD vivado 2018.3 threads 24 usr_access c5ec0001
BUILD impl pb_harness_cells 7413
BUILD impl pb_uart_cells 133
BUILD impl mmcm u_eth_clk/u_mmcm MMCME2_ADV_X0Y3
BUILD impl cdc_max_delay sysclk <-> clkout0 8.000 ns datapath_only
BUILD wns 1.296 whs 0.078
BUILD files cseu_u12_top.ebd cseu_u12_top.ebc cseu_u12_top.bit
BUILD region_check ok
BUILD done ok
```

G2 判定逐项结果：

- 时序：WNS `1.296` ns，WHS `0.078` ns，均不小于 0。
- `build.log` 的 `CRITICAL WARNING` 行数：0；`build/build_log_critical.txt` 为空。
- 综合后约束：`pb_harness_cells 7413`（>0），`pb_uart_cells 133`（>0），MMCM 位于 `MMCME2_ADV_X0Y3`，`cdc_max_delay` 恰 1 行。
- DUT 资格：`dut_srl=0`、`dut_lutram=0`、`dut_dsp=0`、`dut_bram=0`。
- 层次计数：`dut_iter_hier=12`。
- 区域隔离：`dut_cells_off_grid=0`、`shared_cell_columns=0`、`foreign_pips_in_dut_columns=0`、`foreign_pips_unique=0`、`foreign_nets=0`。
- `BUILD region_check ok` 存在。

实现后层次利用率中 `u_dut`（`cordic_sin_u12`）一行：Total LUTs `617`，Logic LUTs `617`，LUTRAMs `0`，SRLs `0`，FFs `634`，RAMB36 `0`，RAMB18 `0`，DSP48 `0`。完整行和 12 个迭代级行见 `build/util_dut_hier_extract.txt`；完整报告见 `build/util_impl_hier.rpt`。

## 4. 区域检查记录

`build/region_check_summary.txt` 全文要点：

```text
REGION_CHECK dut_primitives 1472
REGION_CHECK dut_columns 13
REGION_CHECK dut_column_list 1:18 1:19 1:20 1:21 1:22 1:23 1:25 1:26 1:27 1:28 1:29 1:30 1:31
REGION_CHECK dut_cells_off_grid 0
REGION_CHECK shared_cell_columns 0
REGION_CHECK dut_srl 0
REGION_CHECK dut_lutram 0
REGION_CHECK dut_dsp 0
REGION_CHECK dut_bram 0
REGION_CHECK dut_iter_hier 12
REGION_CHECK foreign_pips_in_dut_columns 0
REGION_CHECK iface_pips_in_dut_columns 106501
REGION_CHECK dut_pips_outside_grid 0
REGION_CHECK foreign_pips_unique 0
REGION_CHECK foreign_nets 0
REGION_CHECK iface_pips_unique 1298
REGION_CHECK iface_nets 30
REGION_CHECK iface_pips_clock 456
```

其中 `dut_primitives`、`dut_column_list`、`dut_pips_outside_grid` 与 `iface_*` 按任务卡只记录；其余判定项均满足。

## 5. 构建产物（主机保留，未推送二进制）

产物目录：`/home/xdu/l/cordic_seu_work/20261202-u12-build/build`。

`build/artifacts.sha256`：

```text
fa46e8d8becf489549aa8f34a5fec84ef0b151da9f1c954cb4984f4a202daf64  cseu_u12_top.bit
367bc90029ff1a0d0b79b540bb9eed41375d9c54492fa78743c5c9ede2d79180  cseu_u12_top.ebd
cd27c0a68935908c4cc01d216e17198930c82c19b0507de654424336946f6c30  cseu_u12_top.ebc
9042194ec98af53895e00dde1ce35908a0ad83f46d4e10249f51064a65bb4d13  cseu_u12_top_routed.dcp
```

交回前在主机产物目录中用 `sha256sum -c` 复核以上四项，全部匹配。bit / ebd / ebc / dcp 均未放入结果目录、未推送；只推送哈希与路径。结果目录中没有超过 50 MB 的文件。

## 6. 异常与停止条件

无异常；未触发任务卡第 5 节停止条件。没有改代码、换参数或重跑凑通过。`steps.log` 末行：`2026-12-01T17:01:22Z U12_BUILD DONE ok`。

## 7. 文件说明

- 实际命令：`COMMANDS.txt`
- 源状态：`SOURCE.txt`
- 环境：`env/environment.txt`
- 步骤账本：`steps.log`
- 运行控制台：`console.log`
- G1 原始记录：`sim/u12/`
- G2/构建报告：`build/`
- 结果清单：`MANIFEST.sha256`

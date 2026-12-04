# RESULT — 20261202-u12-census

任务：12 级无防护基线的普查、分组与靶点（G4，并为 G5 生成靶点）。源码工作树 `~/l/cordic_seu_wt/u12-census`，HEAD/任务提交 `5d602edb34008ad78c67e2f1ec4abb7fb2e70066`。构建目录 `/home/xdu/l/cordic_seu_work/20261202-u12-build/build`。

时间窗口（UTC）：2026-12-01T17:42:38Z → 2026-12-01T17:45:42Z。

**末行判定：`U12_CENSUS DONE ok`。**证据层级：实现（routed）检查点的只读查询与离线 Python 分析。未综合、未实现、未上板、未注入、未做故障仿真、未推 `main`。

## 1. 输入与导出核对

- 任务材料 MANIFEST：38/38 OK。
- 构建产物 bit/ebd/ebc/routed dcp：导出前 4/4 SHA-256 核对成功，导出后复查仍 4/4 成功。
- Vivado 2018.3 只读打开 routed dcp，导出 X0Y1；`CENSUS_DUMP done ok`。
- DUT 帧列与构建区域检查一致：`1:18 1:19 1:20 1:21 1:22 1:23 1:25 1:26 1:27 1:28 1:29 1:30 1:31`（13 列）。
- `dut_primitives=1472`，`dut_cells_off_grid=0`，`dut_cells_outside_region=0`。

## 2. 普查结果

- 总必要位（DUT 列）：**102,330**。
- 类别计数：`lut_init 47,168`、`routing 48,774`、`clb_ff_mux 5,366`、`carry4 926`、`dynamic 0`、`unknown 96`。
- `bits_on_foreign_nets=0`；`dynamic=0`。
- 自检：G1 DUT 列 20,379/20,379 行、5,067/5,067 distinct pass；G1 region 20,385/20,385 行、5,073/5,073 distinct pass；G2 DUT 列 594/594 pass；G3 report 737/737 consistent。
- 离线重算：`census_bits.tsv.gz` 与 `selfcheck.json` 均逐字节相同。
- `census_bits.tsv.gz` 解压内容 SHA-256：`d4cdff338a1012ef498ec20ff5c0ee3cd25ee87beaa04a1786675d5328ce694e`。

## 3. 分组结果（`split/subclass_console.txt` 全文）

```text
SUBCLASS census_bits_content_sha256 d4cdff338a1012ef498ec20ff5c0ee3cd25ee87beaa04a1786675d5328ce694e
SUBCLASS seed a022f98e1edcc14e50f16847499778ba910837f74d100ff63595782967060507
SUBCLASS population_bits 102330
SUBCLASS strata 470
SUBCLASS split dev 51323 H1 25526 H2 25481
SUBCLASS subclass carry4.fold 16 dev 8 H1 4 H2 4
SUBCLASS subclass carry4.output 64 dev 32 H1 16 H2 16
SUBCLASS subclass carry4.xy 585 dev 314 H1 136 H2 135
SUBCLASS subclass carry4.z 261 dev 141 H1 60 H2 60
SUBCLASS subclass clb_ff_mux.flags 162 dev 106 H1 28 H2 28
SUBCLASS subclass clb_ff_mux.fold 52 dev 26 H1 13 H2 13
SUBCLASS subclass clb_ff_mux.mixed 143 dev 76 H1 34 H2 33
SUBCLASS subclass clb_ff_mux.output 190 dev 96 H1 47 H2 47
SUBCLASS subclass clb_ff_mux.unused 75 dev 38 H1 19 H2 18
SUBCLASS subclass clb_ff_mux.xy 3295 dev 1660 H1 826 H2 809
SUBCLASS subclass clb_ff_mux.z 1449 dev 732 H1 360 H2 357
SUBCLASS subclass lut_init.flags 768 dev 384 H1 192 H2 192
SUBCLASS subclass lut_init.fold 768 dev 385 H1 192 H2 191
SUBCLASS subclass lut_init.mixed 64 dev 32 H1 16 H2 16
SUBCLASS subclass lut_init.output 3904 dev 1957 H1 974 H2 973
SUBCLASS subclass lut_init.xy_adder 28672 dev 14338 H1 7167 H2 7167
SUBCLASS subclass lut_init.z_adder 12992 dev 6527 H1 3233 H2 3232
SUBCLASS subclass routing.const 2918 dev 1460 H1 729 H2 729
SUBCLASS subclass routing.ctrl_io 5441 dev 2724 H1 1359 H2 1358
SUBCLASS subclass routing.dir 6690 dev 3349 H1 1672 H2 1669
SUBCLASS subclass routing.flags 815 dev 420 H1 199 H2 196
SUBCLASS subclass routing.fold 286 dev 144 H1 71 H2 71
SUBCLASS subclass routing.output 2075 dev 1038 H1 519 H2 518
SUBCLASS subclass routing.xy 23760 dev 11889 H1 5939 H2 5932
SUBCLASS subclass routing.z 6789 dev 3399 H1 1697 H2 1693
SUBCLASS subclass unknown.ecc 96 dev 48 H1 24 H2 24
SUBCLASS lut_status addressable 4755 dead 1760 float0 27405 unread 13248
SUBCLASS done ok
```

`subclass_bits.tsv.gz` 已推送；文件记录：gzip SHA-256 `8be4b60adb8765f6adcc75e2608772af84481aa84d442e88047e01e41410864c`，解压内容 SHA-256 `1a3f5154d95cf7d0ac9f7099ab326a6476ffa9fefbcd603f2a4dc57f12bdd206`，6,928,307 字节。

## 4. 靶点结果

- 未识别角色数：**0**。
- 排除总数：**8,530**，其中 `routing.ctrl_io 5,441`、`routing.const 2,918`、`clb_ff_mux.unused 75`、`unknown.ecc 96`；排除类别之外的其他组 0。
- 靶点总体：**93,800**。
- 抽样：5,000 位；按大类计数 `carry4 44`、`clb_ff_mux 287`、`lut_init 2,521`、`routing 2,148`。
- 靶点文件 `targets/u12_targets.tsv` SHA-256：**`aaf4dabf47b4bc2e12a7860847f78c807b40523ff70892dc19c2a5d5cbdb7fe2`**。
- 靶点脚本末行：`U12_TARGETS ok n 5000 population 93800 targets_sha256 aaf4dabf47b4bc2e12a7860847f78c807b40523ff70892dc19c2a5d5cbdb7fe2`。

## 5. 异常与卫生

无异常；未触发任务卡第 4 节停止条件。结果目录约 9.4 MB、31 个文件，无超过 50 MB 文件，无 bit/ebd/ebc/dcp 构建二进制。未改代码、参数或靶点，未重抽。

## 6. 文件说明

- 实际命令：`COMMANDS.txt`
- 源状态：`SOURCE.txt`
- 环境：`env/`
- 导出：`dump/`
- 普查：`census/`
- 分组：`split/`
- 靶点：`targets/`
- 步骤账本：`steps.log`
- 运行控制台：`console.log`
- 结果清单：`MANIFEST.sha256`

# host/

主机端程序，在实验室主机上运行（Python 3.10，只用标准库和 pyserial）。注入部分由 `reference/taes/platform/chain/host/scripts/k7_cram/` 移植；移植映射见 `docs/stage0/`。

| 文件 | 作用 | 加入的提交 |
|---|---|---|
| `cseu/proto.py`、`cseu/board.py` | harness 串口帧协议（PING、WR_STIM、RUN、RD_OUT、SEM_CMD、SEM_READ、STATUS 等）与板卡对象 | `a8f7a9e` |
| `cseu/stim.py` | 冻结输入序列集 S 的布局与期望输出（由 `model/golden/c1_expected.hex` 得出）；E5 新序列的镜像与第三段输出布局（`layout_e5`、`out_layout_e5`，FREEZE_v1 E5） | `a8f7a9e`；E5 部分见任务 `20261111-lab-e5health`、`20261111-lab-e5udp` |
| `cseu/udp.py` | 输出经网口回传（UDP），失败时退回串口 RD_OUT | `80ef3d3`（D015 并入） |
| `health_check.py` | 板上健康检查：输入、两段运行、全部输出与位精确模型逐位比对；`--image e5` 再加新序列的第三次运行 | `a8f7a9e`；`--image e5` 见任务 `20261111-lab-e5health`、`20261111-lab-e5udp` |
| `udp_stress.py` | 网口回传压力测试 | `80ef3d3`（D015 并入） |
| `inject.py` | 单发 CRAM 注入（计划 V2 §3.6），有效性规则 E1–E6，靶点先过 `mapping/holdout_guard.py` | `f8179d3`（D028） |
| `calib_compare.py` | 映射校准的比对与判定（实测输出对 L1 预测，H1 / H0 / MISMATCH） | `f8179d3`（D028） |
| `campaign_summary.py` | 注入批次的汇总与核对：逐发重建存下的输出并核对 SHA-256，按类、子类统计结果，重复发、对照发、无效原因、耗时 | `61d9e53`（D033） |
| `tests/sim_board.py` | 软件模拟板卡，只用于本机试跑 `inject.py` 与 `calib_compare.py` 的主机逻辑；不模拟 SEM，也不模拟 FPGA | `f8179d3`（D028） |

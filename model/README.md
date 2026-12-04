# model/

阶段 1：独立的高精度 $\sin$ 参考、位精确整数模型。
阶段 3：L1 网表级故障仿真（起点 `reference/taes/fault_shapes/`）、L2 结构模型（触发集 $T_b$ + 误差递推）。
L1、L2、L3 的分层见 `docs/plan/计划审核意见_v1_20261109.md` A6。

| 文件 | 作用 | 加入的提交 |
|---|---|---|
| `cordic/` | 冻结规格、高精度参考、位精确整数模型 | `6e02315` |
| `golden/c1_expected.hex` | 冻结 DUT 在全部 4096 个相位码上的期望输出 | `1e5c2e8`（D008） |
| `tests/test_model.py`、`pilot_health.py` | 模型自检、试点健康检查 | `6e02315` |
| `l1_adder.py` | L1 网表级故障仿真：x / y 加减法器 LUT INIT 位，从布线后网表导出与 `.ebc` 帧逐轮重建寄存器；没接线的 LUT 引脚按 1 或 0 两种假定 | `f8179d3`（D028） |
| `calib_select.py` | 映射校准选位（只用开发集）、两种假定的预测、打靶顺序 | `f8179d3`（D028） |
| `l1_batch.py` | 批量 L1：一个 LUT INIT 子类的全部开发位。调用 `l1_adder.py`，不改它；只对会选中该 INIT 位的相位码做故障仿真，并抽位用原程序全量核对。结果在 `analysis/stage2_l1/` | D037、D038 |
| `l2_xy.py` | L2 结构模型：x / y 加减法器 LUT INIT 位。规则 T（触发集）、C（进位链局部注入）、M（位段与触发器）、D（判向不变）、P（精确传播）；不带故障仿真网表，不存误差表。推导见 `docs/stage3/`，核对见 `analysis/stage3_l2/` | D039、D040 |
| `l2_z.py` | L2 结构模型：z 加减法器 LUT INIT 位。引用 `l2_xy.py` 的规则 T、C、M（不改它），加规则 F（LUT 直接驱动触发器），判向和传播换成 Dz、Pz（判向取自带故障的 z）。只在开发集上核对过，还没有留出检验。推导见 `docs/stage3/`，核对见 `analysis/stage3_l2/` | D051 |

L1 是独立核对工具，不单独满足计划 V2 验收条件 2（§3.4）。满足这一条的是 L2。

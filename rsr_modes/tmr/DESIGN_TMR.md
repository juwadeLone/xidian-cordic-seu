# DESIGN_TMR — 六模式分区三模（partitioned TMR）设计说明

任务卡 `campaigns/20261206-lab-rsr-modes-tmr/task/TASK.md`（卡提交 `103029d7`）第 3.1 节要求的设计文档。
结构取 Tc（`tmr12-v0` `d28a44271` 的 `rtl/tmr/cordic_sin_tmr12_tri.sv`，`REGISTER_VOTERS=0`、`TRIM_VOTERS=0`），
数值行为与 `rsr_modes/rtl/cordic_unprot_modes.sv`（12 级无防护核）逐位一致。

## 1. 层次与实例名

```
cordic_tmr_modes  (parameter [15:0] MODE = "CR"; 端口同 cordic_unprot_modes)
├── gen_dom[0..2]  (generate，域 d = 0,1,2；三份完全同构)
│   ├── u_pre      tmr_modes_pre   组合预处理（无寄存器），对应 Tc 的 u_fold
│   ├── g_r0x/g_r0y/g_r0z/g_r0n/g_r0v   R[0] 寄存器（只为边界 0 表决字段生成，见 §3）
│   ├── gen_st[0..11]  rsr_modes_stage #(.J(j), .NST(13), .UNPROT(1), ...) u_st
│   │       第 j 级（J=j），输入 = 边界 j 投票器输出，输出 = 边界 j+1 寄存器
│   ├── 边界投票器（组合），见 §2：边界 0 = g_v0_cr / g_v0_hr / g_v0_lr / g_v0_vec（按模式取一）.u_vot；
│   │       边界 1..11 = gen_votm[1..11].g_vm_cr（CR）或 .g_vm_nc（其余）.u_vot；
│   │       边界 12 = g_v12_cr / g_v12_lr / g_v12_lv / g_v12_hr / g_v12_vec（按模式取一）.u_vot
│   └── u_round    tmr_modes_round  组合输出舍入（无寄存器），对应 Tc 的 u_round
├── u_vot_out     tmr_voter        末端投票器（组合），对应 Tc 的 u_vot_out
└── q0_r / q1_r / valid_q          一份输出寄存器（不三模），对应 Tc 的 sin_q/valid_q
```

- 输入端口 `clk, rst, ce, i_valid, i_x, i_y, i_z` 三域共用（同 Tc 的 `i_phase` 口径）；
  `o_ready = 1'b1`；`o_valid, o_q0, o_q1` 由末端投票器后的唯一输出寄存器给出。
- 边界定义（卡 3.2）：边界 0 = R[0] 寄存器输出；边界 b（1..12）= 第 b−1 级（J=b−1）输出寄存器。
  边界 b（0..11）的投票器输出驱动域 d 的第 b 级（J=b）输入；边界 12 的投票器输出驱动域 d 的 `u_round`。
- 投票器为组合逻辑 `(a&b)|(b&c)|(a&c)`，后面不接寄存器（`REGISTER_VOTERS=0` 口径）。
  每个边界每域一个实例，共 13×3 = 39 个；三个域的同名边界投票器看到同一组三域寄存器，
  但各自只驱动本域下一级。
- 末端：三个域 `u_round` 的候选 `cand[d]` 进 `u_vot_out` 一次表决，后接一份输出寄存器。

## 2. 表决字段与位宽（卡 3.2 规则；字段位宽 x=19, y=19, z=18, neg=1, v=1）

投票器输入/输出总线按规范序 `{x, y, z, neg, v}`（x 最高位）拼接，只含被表决字段，
缺席字段直接略去（编译期常数，不表决、不生成寄存器，下游接常数——照 Tc 边界 0 对 x/y 的做法）。

6 × 13 位宽表（行=模式，列=边界；b1–b11 全部相同）：

| MODE | b0 (R[0]) | b1..b11 (级输出) | b12 (末边界) |
|---|---|---|---|
| CR | 20 `{z,neg,v}` | 58 `{x,y,z,neg,v}` | 21 `{y,neg,v}` |
| CV | 39 `{x,y,v}`   | 57 `{x,y,z,v}`    | 38 `{x,z,v}`   |
| LR | 57 `{x,y,z,v}`  | 57 `{x,y,z,v}`    | 20 `{y,v}`     |
| LV | 39 `{x,y,v}`   | 57 `{x,y,z,v}`    | 19 `{z,v}`     |
| HR | 19 `{z,v}`     | 57 `{x,y,z,v}`    | 39 `{x,y,v}`   |
| HV | 39 `{x,y,v}`   | 57 `{x,y,z,v}`    | 38 `{x,z,v}`   |

- CR 三类边界 = 20 / 58 / 21 位，与 Tc 的 W0=20、VW=58、WF=21 完全一致（CR 数值上即 Tc）。
- 各边界表决字段（卡 3.2 表，已逐行对照 `cordic_unprot_modes.sv` 与
  `rsr_modes_out_lane` 的字段选择 F0/S0/F1/S1、HAS_Q1、CR 取负核对，相符）：
  - b0：CR `{z,neg,v}`；CV/LV/HV `{x,y,v}`；LR `{x,y,z,v}`；HR `{z,v}`。
  - b1..b11：CR `{x,y,z,neg,v}`（58 位）；其余五种模式 `{x,y,z,v}`（57 位）——
    非 CR 模式的 neg 在预处理就是编译期常数 0（`f0_d = 1'b0`），逐级恒为 0，
    按卡 3.2 视作编译期常数字段：不表决、不进表决总线，级输入 `in0_neg` 直接接 0
    （级内 `q_neg` 寄存器是 `rsr_modes_stage` 自带、只读复用，D 恒为 0，数值不变）。
  - b12：只表决输出舍入真正读取的字段——F0 字段恒读；F1 字段仅双输出模式
    （CV/HR/HV，HAS_Q1）读；neg 仅 CR 读（取负）；v 恒读（valid）。
- 已知并接受（卡 3.2）：CR/HR 第 0 级输入 y 恒 0 → 边界 1 的 x 寄存器恒为 X0C
  （CR=19'h136c3，HR=19'h26a3d），是取值不变的真寄存器，照常表决。

### R[0] 寄存器字段（每域相同；括号内为 FF 数 = b0 位宽）

| MODE | 寄存器字段 | 常数（不表决、不生成寄存器） |
|---|---|---|
| CR | z0(18), neg0(1), v0(1) = 20 | x0=X0C=19'h136c3, y0=0 |
| CV | x0(19), y0(19), v0(1) = 39 | z0=0, neg0=0 |
| LR | x0(19), y0(19), z0(18), v0(1) = 57 | neg0=0 |
| LV | x0(19), y0(19), v0(1) = 39 | z0=0, neg0=0 |
| HR | z0(18), v0(1) = 19 | x0=X0C=19'h26a3d, y0=0, neg0=0 |
| HV | x0(19), y0(19), v0(1) = 39 | z0=0, neg0=0 |

- 预处理 `u_pre`（组合）对每域各算一份 `z0_d/x0_d/y0_d/f0_d`（与 unprot 第 97–137 行同一组合锥：
  CR 象限折叠 zq、符号扩展 `<<<6/<<<5`、X0C/零常数）；R[0] 寄存器只对表决字段以 `ce` 捕获
  （数据字段无 rst；v0 带 rst，同 unprot）。非表决字段在级输入处直接接常数。

## 3. 末端投票器与输出寄存器

- `u_round`（组合，无寄存器）：数值行为 = `rsr_modes_out_lane` 的组合部分——
  `ext_field`/`rnd_sat_field`、各模式 F0/S0/F1/S1、CR 的 `n ? -r0 : r0` 取负、
  HAS_Q1（CV/HR/HV）时的第二舍入字 q1。输入为边界 12 的表决字段（未表决输入接 0，不读）。
- 候选总线 `cand[d]`：单输出模式（CR/LR/LV）13 位 `{q0[11:0], valid}`；
  双输出模式（CV/HR/HV）25 位 `{q0[11:0], q1[11:0], valid}`，valid 恒为 bit0。
- `u_vot_out`：`tmr_voter #(.W(13 或 25))`，一份表决三个域候选。
- 输出寄存器（唯一一份，不三模）：`q0_r <= om[CW-1 -: 12]`、`q1_r <= om[12:1]`（仅双输出）、
  `valid_q`（rst→0，否则 ce 捕获 `om[0]`）。`o_ready=1'b1`。

## 4. 属性（对应 Tc）

| 处 | 属性 | Tc 对应 |
|---|---|---|
| `cordic_tmr_modes` / `tmr_modes_pre` / `tmr_modes_round` / `tmr_voter` 模块头 | `(* keep_hierarchy="yes", use_dsp="no" *)` | 同 tri/round/voter/fold |
| 每个 `u_pre`、每个 `u_vot*`（含 `u_vot_out`）实例 | `(* keep_hierarchy="yes" *) (* dont_touch="yes" *)` | u_fold、各 u_vot* |
| 每域 `u_round` 实例 | `(* keep_hierarchy="yes" *) (* dont_touch="yes" *)` | Tc 的 u_round 只有 `keep_hierarchy`（见下“与 Tc 不对应之处”） |
| 各域 R[0] 寄存器 | `dont_touch="yes"`；单比特（neg0/v0）加 `shreg_extract="no"` | fz/fneg/fv |
| 输出寄存器 `valid_q`、`q0_r`、`q1_r` | `shreg_extract="no"` + `dont_touch="true"` | Tc 的 `sin_q` 无属性，`valid_q` 只有 `shreg_extract="no"`（见下“与 Tc 不对应之处”） |
| `rsr_modes_stage` 内部属性 | 模块自带（只读复用，不改） | — |

与 Tc 不对应之处：
- **属性（第 1 轮审查第 5 节第 4 项；RTL 不改，只在此记录）：**
  - 每域 `u_round` 实例多带了 `dont_touch="yes"`；Tc 的 `u_round`（tri 第 241 行）只有 `keep_hierarchy="yes"`；
  - 输出寄存器 `q0_r`、`q1_r`、`valid_q` 带 `shreg_extract="no"` + `dont_touch="true"`；Tc 的 `sin_q`（tri 第 252 行）没有属性，
    `valid_q`（tri 第 253 行）只有 `shreg_extract="no"`。原表写的“tri 与 out_lane 同”与 tri 源码不符，已改正；
  - 面积影响：G4 中舍入（123 LUT）和末端投票器（13 LUT）与 TC 相同，输出寄存器 FF 相同，未见差别（OOC 布线后层次报告）。
- 结构：级模块用 `rsr_modes_stage`（UNPROT=1，含旁路/签名口但全部接常数）
而非 `cordic_sin_iter`；预处理为全模式 R[0] 组合锥而非仅象限折叠；舍入为全模式字段选择
而非单字段 y+neg；投票器/舍入/预处理实例数 = 39+1 / 3 / 3（Tc 同为 39+1 / 3 / 3）。

## 5. 延迟

R[0] 1 拍 + 12 级各 1 拍 + 输出寄存器 1 拍 = **14 个 ce 拍**（从首个被接受输入
`i_valid && o_ready && ce` 到首个 `o_valid`），与 `cordic_unprot_modes` 相同；
投票器全为组合逻辑，不增加寄存级。H2 实测核对。

## 6. 注入 force 的层次路径（卡 4.2）

TB 中 DUT 实例名 `dut`（`cordic_tmr_modes`）：

- **S 类**（级寄存器，域 d=`j mod 3`，第 j 级输出 = 边界 j+1）：
  `dut.gen_dom[<d>].gen_st[<j>].u_st.q_x / q_y / q_z / q_neg / q_v`
  （整体 force；影子为测试台寄存器 `sh`，写法照 P2B X1：布防时 `sh` = 被测寄存器当前值、所选位改卡住值，
  之后 `always @(posedge clk) if (ce) sh <= <D 输入 u_st.d_x/d_y/d_z/a_neg/a_v> | mask`（卡 0 为 `& ~mask`），非阻塞赋值，
  被 force 寄存器与真寄存器同在时钟沿更新，只有所选位卡住）。
- **Z 类**（域 0 的 R[0]，字段 ∈ F(0)）：
  `dut.gen_dom[0].g_r0x.x0 / g_r0y.y0 / g_r0z.z0 / g_r0n.n0 / g_r0v.v0`
  （整体 force；影子写法同 S 类，自然次态取 `u_pre` 对应输出 `o_x/o_y/o_z/o_neg` 或 `launch`）。
- **V 类**（域 1 边界 6 投票器输出；总线位宽随模式：CR 58 位 `{x,y,z,neg,v}`，
  其余 57 位 `{x,y,z,v}`——x 字段在 CR 为 `maj[57:39]`、其余为 `maj[56:38]`）：
  首选 `dut.gen_dom[1].gen_votm[6].g_vm_cr.u_vot.maj`（CR）或 `dut.gen_dom[1].gen_votm[6].g_vm_nc.u_vot.maj`（其余五种模式）（整体 force；
  影子 = 三域边界 6 寄存器按位多数再改所选位，在 TB 中由
  `dut.gen_dom[*].gen_st[5].u_st.q_*` 按对应总线拼接算出）。
  补发：`dut.gen_dom[1].gen_st[6].u_st.in0_x`（域 1 第 6 级输入端口整体 force，影子同上切片）。
- **N 类**（反证）：`dut.q0_r`（共用输出寄存器，整体 force，影子写法同 S 类，自然次态 = `om` 的 q0 切片、bit0 卡 1）。
- **第 1 轮写法（已作废）：**S、Z、N 类曾在下降沿用阻塞赋值更新影子并立即 force，被测寄存器提前半拍换成下一拍的值，
  实际注入的是“整个字段错一拍”。第 1 轮审查后改为上面的写法，旧结果保留在结果目录 `trials/inj_negedge_shadow/`。

### 可见性门与不等拍数口径

- 不等拍数 `ne`：被注入字段与另两域同一字段（V 类为三域边界 6 投票器输出切片，即三域第 6 级读到的 `in0_*`）不相等的拍数，
  在每个时钟沿后 `#1` 采样，用 `$isunknown` 过滤 X/Z 后用 `!=` 比较。
- **v 门用表决后的 v**：只统计三域下游读到的表决后 v 都为 1 的拍——S 类边界 b≤11 用三域第 b 级的 `in0_v`，
  边界 12 用三域 `u_round.i_valid`；Z 类用三域第 0 级的 `in0_v`；V 类用三域第 6 级的 `in0_v`。
  原因：卡 3.4 字面写“三个域的 v 都为 1”，但对 v 字段本身的注入，被注入域的 v 为 0 的拍按字面就不计，无法计数；
  表决后的 v 不受单域注入影响，等于健康 v。第 1 轮审查第 5 节第 1 项认可此口径。
- 预查 `n_diff`（Python 位精确模型）数的是同一批 4096 个 IN 向量中所选位不等于卡住值的个数；按上面的口径，
  S、Z、V 每一行都应有 `ne = n_diff`（第 1 轮审查第 6 节新增判据）。

## 7. TRIM 参数与投票器裁位（任务 20261206-lab-rsr-modes-tmrtrim）

- `cordic_tmr_modes` 新增 `parameter integer TRIM = 0`；`cordic_tmr_modes_clean` 透传。
- **TRIM = 0：**与 `20261206-lab-rsr-modes-tmr` 返工后的电路完全相同。所有 generate 块名、实例名、寄存器名与
  实例化顺序逐字不变；TRIM 分支只另起新块名（`g_r0t`、`g_v0t`、`g_vmt`、`g_v12t`），原块不加外层 generate。
- **TRIM = 1：**投票器只接保留位，位宽 = 该边界的保留位数；下游展开时保留位接投票后的值、const/unread 位接常数、
  alias 位接同值位投票后的值；各域 R[0] 合并为一个压缩寄存器 `g_r0t.r0c`，只含保留位（带 `dont_touch`，被裁位不生成）。
  级模块、预处理、舍入、末端投票器、输出寄存器不改。
- **唯一数据来源：**`trim_tables.svh` 由 `trim/gen_trim_svh.py` 从裁位表 `trim_table.tsv` 生成，RTL 不手写位表。
  压缩字内位序：x 保留位升序、y、z、neg（若表决）、v（末位）。

裁位后每个模式每个边界的投票器位宽（6 × 13）：

| 模式 | b0 | b1 | b2 | b3 | b4 | b5 | b6 | b7 | b8 | b9 | b10 | b11 | b12 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| CR | 13 | 42 | 54 | 58 | 58 | 58 | 58 | 58 | 58 | 58 | 58 | 30 | 17 |
| CV | 25 | 39 | 53 | 57 | 57 | 57 | 57 | 57 | 57 | 57 | 57 | 45 | 29 |
| LR | 37 | 45 | 45 | 45 | 48 | 48 | 48 | 47 | 46 | 45 | 44 | 28 | 15 |
| LV | 25 | 35 | 36 | 48 | 48 | 48 | 48 | 47 | 46 | 45 | 44 | 18 | 15 |
| HR | 13 | 56 | 57 | 57 | 57 | 57 | 56 | 56 | 56 | 56 | 56 | 40 | 29 |
| HV | 25 | 55 | 57 | 57 | 57 | 57 | 56 | 56 | 56 | 56 | 56 | 45 | 30 |

### 6 节补充：TRIM=1 下的注入口径

- **位号映射：**用例表仍按（字段，位）列出；生成脚本按裁位表把所选位换算成压缩位号写进用例表（`pos` 列）。
  落在被裁位上的行：S 类照常注入（寄存器位仍在），结局记 `trimmed`；Z、V 类目标不存在，不运行，记 `n/a-trimmed`。
- **Z 类：**force `dut.gen_dom[0].g_r0t.r0c`（整体 force），影子取 `u_pre` 输出经压缩后的切片，所选压缩位改卡住值；
  写法同 TRIM=0（上升沿、非阻塞、卡位用 `| mask`）。
- **V 类：**force `dut.gen_dom[1].gen_votm[6].g_vmt.u_vot.maj`（压缩后，宽度随模式与边界）。
  影子 = 三域边界 6 压缩投票器输入的按位多数再改所选位。逐拍核对与补发仍以域 1 第 6 级 `in0_*` 为对象，
  比较值是把影子按裁位表展开后的字段（const/unread 填常数，alias 填目标位）。可见性按展开后的三域 `in0_*` 计数。
- **S 类：**级模块不变，位号不变。

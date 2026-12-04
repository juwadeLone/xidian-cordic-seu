# ADDENDUM 2026-11-30 — v4 RTL 仿真证据补归档与更正

归档后作者指出：v4 的 26 项 xsim 回归当时跑在 `/tmp/xsim_v4p_v4`，未顺手归档回工作区；作者已用 `cp -a`（保留原时间戳）将其归回 `rsr_v4p/sim/out_v4/`。本附件是归档者对该证据链的独立核验，**RESULT.md 中"未找到 v4 RTL 仿真记录"的说法据此更正**（原文保留在 git 历史 `35b1e3d7f`）。

## 核验结论：证据链闭环，通过

1. **编译对象正确**：`xvlog.log`（SHA-256 `a4dce38f…413c38`）明确记录编译 `rtl/cordic_sin_rsr_v4p_v4.sv`（模块 `rsr_v4p_v4_stage`、`rsr_v4p_v4_out_lane`、`rsr_v4p_v4_ctrl`、`cordic_sin_rsr_v4p_v4`、`cordic_sin_rsr_v4p_v4_clean`）与 `sim/tb_rsr_v4p_v4.sv`；`xelab.log` 建快照 `sim_v4`。
2. **26/26 PASS**：`xsim.log`（SHA-256 `bdeb60af…f46d21f`）含 26 个 `[PASS]` 行——清洁向量逐拍比对 3 项（1–3）+ 传统单/双错 F1–F13 + 针对 v2/v3 逃逸机理的定向注错 F14–F23，结尾 `ALL RSR-v4P v4 OFFICIAL XSIM TESTS PASSED (0 ERRORS)!`，`$finish` 于 6,111,106 ns。
3. **时间链严格有序**（文件 mtime，`cp -a` 保留）：
   - 21:07:07 `rtl/cordic_sin_rsr_v4p_v4.sv` 定版
   - 21:09:31 `sim/tb_rsr_v4p_v4.sv` 定版
   - 21:09:49 xvlog/xelab，21:09:50–21:11:32 xsim 完整运行（会话起止与日志内时间一致）
   - 21:16:49 `cseu_rsr_top_v4p_v4.bit` 生成
4. **调试迭代痕迹自洽**：两份备份日志 `xsim_2470917.backup.log`（21:03–21:04，含 5 个 FAIL）、`xsim_2496779.backup.log`（21:07–21:09，含 2 个 FAIL）与"先调试后通过"的过程一致，已一并归档。
5. 仿真用的是主机上第二份 Vivado 安装 `/home/xdu/vivado18_3/Vivado/2018.3`（与 `/tools/Xilinx` 同为 2018.3 build 2405991）。
6. `sim_v4.wdb` 波形库未归档（260,603 字节，SHA-256 见 `sim_evidence/wdb_v4.sha256`），仍在主机工作区。

## 判读提示（非证据问题，供作者参考）

- F12（z0_reg[15] 共模）与 F9/F11 的 PASS 判据是**安全报警**而非输出正确：F12 一行 `tail_bad=4220/4220`（输出全错但报警、判定通过）。写论文引用"26/26 PASS"时建议说明各场景的通过判据分两类（恢复正确 / 安全报警）。

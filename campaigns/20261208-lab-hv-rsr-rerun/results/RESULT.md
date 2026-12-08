# RESULT — campaigns/20261208-lab-hv-rsr-rerun

## 0. 范围与证据层级

- 任务：RSR-HV 阶段 A 全 5,000 发用现行代码重打；阶段 B、Unp、三模、功耗均未动。
- 证据层级：板上实测账本；统计与对照是同一入库代码对该账本的离线重判。
- 本结果不替换审定账本的 q、σ、p̂、u 或容差；重打 q 只作复现记录。恢复瞬态只取本次重打。
- 只使用 JTAG 易失编程（`vivado/program_k7_volatile.tcl`）；未访问配置闪存。

## 1. 时间、代码与网络

- 网络恢复：04:35:32Z 首次 fetch 失败/超时，04:37:24Z `rsr-v0` fetch 成功，用时 112 s；方法为命令级 `GIT_SSH_COMMAND` 经本机 HTTP CONNECT 代理，未改 remote 配置。详见 `env/network_recovery.txt`。
- 任务卡 SHA-256：`ec6b538ee8678344531d87cd78f6d8c0e297ede3b4771dbadd04453bbec6217a`（一致）。
- 代码分支/提交：`modes-hv-rerun` @ `64c799cce6f112d339e3feb9dc21033eb4eae9fb`；没有代码改动，分支直接指向任务卡提交并已推送。`git diff --quiet 138d323e7 HEAD -- rsr_modes host` 返回 0。
- 工作树：`git status --short` 为空（见 `env/environment.txt` 与 `SOURCE.txt`）。
- 健康检查：2026-12-08T04:43:24Z 开始，04:43:51Z 结束，PASS。
- 阶段 A：2026-12-08T04:44:40Z 开始；2026-12-08T05:49:05Z RC=0。
- RESULT 生成（UTC）：2026-12-08T05:53:11Z。

## 2. 环境与材料核对

- KC705 DNA `048752044e16854`，USR_ACCESS `c5f50401`，均一致；串口 `/dev/ttyACM0`，UDP `enp4s0`（192.168.1.100/24）；Vivado v2018.3。注入结束后只读 JTAG 复核：USR_ACCESS `c5f50401`、DNA `048752044e16854`、DONE `1`，均一致，CRC_ERROR `0`（`program/usr_dna_readback_final_jtag.json`）。
- 比特流、靶表、普查汇总、lat15 激励、REF[10..13]、D_tail meta、审定账本的 SHA-256 逐项一致；完整证据在 `env/material_sha256.txt`。比特流/ebc/ebd 路径和哈希在 `env/build_artifact_sha256.txt`，这些二进制未推送。
- 编码说明：注入使用原始 legacy bit15 激励 `923c3ab4…f4b050`；统计用 meta 本身哈希为 `31a104df…fbd06`，其内部记录的 sentinel 原始映像哈希为 `e2f7b96e…`。两种编码解码后的 29,016 个有效向量逐字相同，REF[12] 金色流哈希相同，D_tail 完全相同（`env/stim_logical_equivalence.txt`、`env/dtail_crosscheck.json`）。注入和统计实际使用的材料均严格是任务卡命令指定的文件。

## 3. 初始健康检查（rsr_health 首次上板）

- 总结：`ok=True`，ping USR `c5f50401`，DNA `048752044e16854`，`stim_crc=0x351eba3d`。

| 检查 | ok | reasons | n_in/n_out | CRC | mask/mis/nevents/alarm/roving | UDP resend/fallback/missing/equal | wrong_nact/wrong_legal/out_sha |
|---|---|---|---|---|---|---|---|
| H_en0 | True | [] | 29016/29016 | 333604f3 | 0/0/0/False/True | 0/0/0/True | 0/0/7afdd52c4a59… |
| H_en1 | True | [] | 29016/29016 | 298432f2 | 0/0/0/False/True | 0/0/0/- | 0/0/bbfc04a7c1f6… |

- H_en0 的 UDP 与 UART 逐字节一致；两次检查完整字段在 `health/health_rsr_hv.json`。

## 4. 阶段 A 完成度与账本完整性

- 完成：**5000/5,000**；次序与靶表逐发一致：`True`；唯一 shot：`True`。
- 最终标签：N=3423，T=1442，A=110，F_alarm=8，F_silent=5，U=12。
- U：12 发，最大连续 1；上限（连续 3 / 累计 >50）未触发。
- 非 U 记录 A/B `wrong_legal` 缺失数：0；核心字段缺失数：0。
- 稀疏记录 gzip 可读：`True`；记录数 960，差分条目 1412300。
- 账本检查总结果：`ok=True`（`stats/ledger_integrity.json`）。

### U 逐发原因

| idx | shot | u_step | u_reason | reprogram |
|---|---|---|---|---|
| 82 | rsrhva_00082 | run_A | hang n_out_A=28996 n_out_B=29016 | False |
| 675 | rsrhva_00675 | run_A | run A transport error: reply timeout (0 of 1 bytes) | True |
| 727 | rsrhva_00727 | run_A | run A transport error: reply timeout (0 of 1 bytes) | True |
| 1831 | rsrhva_01831 | repair | repair_unclean | True |
| 1998 | rsrhva_01998 | run_A | hang n_out_A=22872 n_out_B=29016 | False |
| 2001 | rsrhva_02001 | run_A | hang n_out_A=26456 n_out_B=29016 | False |
| 2037 | rsrhva_02037 | run_A | hang n_out_A=26439 n_out_B=29016 | False |
| 3535 | rsrhva_03535 | run_A | hang n_out_A=29014 n_out_B=29016 | False |
| 4186 | rsrhva_04186 | run_A | hang n_out_A=29004 n_out_B=29016 | False |
| 4510 | rsrhva_04510 | run_A | hang n_out_A=29008 n_out_B=29016 | False |
| 4575 | rsrhva_04575 | repair | repair_unclean | True |
| 4601 | rsrhva_04601 | repair | repair_unclean | True |

## 5. 统计（`stats/hv_rerun_rsr_stats.json`）

- `recovery_transient.legacy_records_skipped` = **0**。

| 量 | n | P50 | P90 | P99 | max |
|---|---:|---:|---:|---:|---:|
| 恢复瞬态 last_wrong_clks | 905 | 6039 | 10299.8 | 16693.9 | 27837 |
| ev_lat_clks | 905 | 6313 | 11792 | 16725 | 31331 |
| wrong_words_legal | 905 | 390 | 2191.4 | 4878.4 | 13864 |

- `wrong_words_legal` 中位数 = 390，最大值 = 13864。
- 吞吐：`mode_notready_N=1921`，`n_valid=29016`，effective_throughput=0.937906067。
- 重打账本 q = 13/4988 = 0.260626%，σ = 1249.707（仅复现记录）。审定账本重算 q = 13/4988 = 0.260626%，σ = 1249.707；审定公布值 0.2606%，σ 1,249.7。

## 6. 与审定账本逐发对照

- 两本账本均用同一提交中的 `modes_stats_paper.rsr_final_label` 重新计算最终标签；不使用账本里可能残留的旧 final_label。
- 共同 shot 5000，次序相同 `True`。
- 两边都非 U 的一致率：**4980/4988 = 0.998396**。
- 全部最终标签不同：8 发；F/非F 不同：**0 发**。逐发明细在 `stats/hv_rerun_vs_approved_f_nonf_diffs.tsv` 与 JSON。

### 6×6 列联表（行=审定，列=重打）

| 审定\重打 | N | T | A | F_alarm | F_silent | U |
|---|---:|---:|---:|---:|---:|---:|
| N | 3423 | 8 | 0 | 0 | 0 | 0 |
| T | 0 | 1434 | 0 | 0 | 0 | 0 |
| A | 0 | 0 | 110 | 0 | 0 | 0 |
| F_alarm | 0 | 0 | 0 | 8 | 0 | 0 |
| F_silent | 0 | 0 | 0 | 0 | 5 | 0 |
| U | 0 | 0 | 0 | 0 | 0 | 12 |

### 全部最终标签不同发（简表；完整字段在 TSV/JSON）

| shot | group | class | 审定标签/原因 | 重打标签/原因 |
|---|---|---|---|---|
| rsrhva_00089 | stage_byp | routing | N / pass | T / pass |
| rsrhva_00994 | stage_mixed | clb_ff_mux | N / pass | T / pass |
| rsrhva_01456 | stage_byp | routing | N / pass | T / pass |
| rsrhva_01674 | stage_byp | routing | N / pass | T / pass |
| rsrhva_03705 | stage_byp | routing | N / pass | T / pass |
| rsrhva_03737 | stage_byp | routing | N / pass | T / pass |
| rsrhva_04738 | stage_byp | routing | N / pass | T / pass |
| rsrhva_04765 | stage_byp | routing | N / pass | T / pass |

### F/非F 不同发（简表）

| shot | group | 审定标签/原因 | 重打标签/原因 |
|---|---|---|---|
| — | — | 无 | 无 |

## 7. 异常、停止条件与不可变项

- 异常/U 已在上表逐发列出；传输超时和 repair_unclean 均按 U 入账，未删改任何记录。需要重编程的记录已由脚本使用同一比特流做 JTAG 易失重编程，日志在 `program/reprogramming/`。
- 停止条件触发情况：**无**。没有连续 3 发 U；累计 U 未超过 50；没有 SHA/DNA/USR 不符；初始健康检查一次通过；没有改 RTL、比特流、激励、REF、靶表、次序、判据或时间常数；没有单独重打个别靶；没有改分母；没有碰配置闪存。
- 构建输出未推送；单文件均小于 50 MB；jsonl 交付均为 gzip。

## 8. 文件说明

- `phase_a/shots.jsonl.gz`、`phase_a/sparse_diffs.jsonl.gz`、`phase_a/console.log` 是原始账本/稀疏记录/控制台。
- `stats/hv_rerun_rsr_stats.json` 是任务卡规定命令输出；`stats/hv_rerun_vs_approved*` 是对照脚本及输出；`stats/ledger_integrity.json` 是完整性检查。
- `MANIFEST.sha256` 覆盖本目录除其自身外的全部文件。本包自身提交号无法在包内预先写入；推送后以 `git ls-remote origin lab` 核验。

# Verification

files: 1038
provenance byte comparisons: PASS
forbidden path/artifact hits: 0
vendor module-definition hits: 0
vendor SHA-256 hits: 0
oversize files (>50 MiB): 0
secret-pattern hits: 0
microphase/vendor-string occurrences: 25

## provenance source commits

- `1445124f47cb06d75e8ba44d3ee0b92c1f7e532c` — CR analysis/public
- `52c18354e6ce0f07b49991d9800183de4804f26b` — CR rsr-v4 code
- `2d90094bcb48341920530dbd69e09177e6e81377` — CR tmr tc2d injection
- `98a939699bf2f9c9e2b8b90155465c4d83cb2d5e` — CR tmr tc2r resource
- `b5419293d3a2103d02487104c3ed89fbf21c88c1` — CR u12 records
- `f24d6303bffe762127fb4d1f3ca5e0ad5a09d1d9` — CR power
- `38a76cf3302b0db494984c92d40f369c76aad8ea` — CR canonical host/model/shell
- `74cac44ebb8d46fb917e21fd0435fd509f984b6f` — six-configuration parameterized RTL/host/power/Vivado (`rsr_modes/`)
- `8d066dde50fb6ba7984491d43b0c90f8f52583b1` — six-configuration bit-exact model accuracy (`20261205-lab-rsr-modes` P1)
- `3f19c78396ee6b9e18c98060ca4fbec1e9412b5d` — CV, LR, LV, HR, HV board campaigns, rescore, power, and HV RSR rerun

## microphase/vendor-string locations (comments or references to excluded files)

README.md:84
rsr_modes/board/rtl/cseu_unp_modes_top.sv:41
rsr_modes/board/vivado/build_modes.tcl:10
rsr_modes/board/vivado/build_modes.tcl:171
rsr_modes/board/vivado/build_modes.tcl:172
rsr_v4p/board_v4/vivado/build_cseu_rsr_v4p_v4.tcl:2
rsr_v4p/board_v4/vivado/build_cseu_rsr_v4p_v4.tcl:35
rsr_v4p/board_v4/vivado/build_cseu_rsr_v4p_v4.tcl:45
rtl/harness/cseu_eth_clk.sv:8
rtl/top/cseu_tc2_top.sv:41
rtl/top/cseu_tc2d_top.sv:43
rtl/top/cseu_u12_top.sv:43
rtl/top/cseu_u12_top.sv:8
sim/run_harness_tmrd_tb.sh:28
sim/run_harness_tmrd_tb.sh:29
sim/run_harness_tmrd_tb.sh:30
sim/run_harness_tmrd_tb.sh:31
sim/run_harness_tmrd_tb.sh:32
sim/run_harness_tmrd_tb.sh:33
sim/run_harness_tmrd_tb.sh:34
vivado/build_cseu_tc2d.tcl:55
vivado/build_cseu_tc2d.tcl:58
vivado/build_cseu_tmr12.tcl:54
vivado/build_cseu_u12.tcl:50
vivado/build_cseu_u12.tcl:53

# Clean production OOC Vivado 2018.3 benchmark for the TMR card kernels
# (task 20261206-lab-rsr-modes-tmr, card section 4.3).
# Copied from rsr_modes/ooc/ooc_modes.tcl (P3-reviewed); identical steps to
# ooc_clean_v4.tcl -- only sources, top, and the MODE generic handling differ.
# top = cordic_tmr_modes_clean (MODE=<CR|CV|LR|LV|HR|HV>), cordic_sin_tmr12_tc or
# cordic_sin_tmr12_tc2 (mode empty: no -generic MODE on synth_design).
lassign $argv srcdir out threads top mode trim
if {$threads eq ""} { set threads 24 }
if {$trim eq ""} { set trim 0 }
set srcdir [file normalize $srcdir]
set out    [file normalize $out]
file mkdir $out
cd $out
set_param general.maxThreads $threads
set part xc7k325tffg900-2

if {$top eq "cordic_tmr_modes_clean"} {
    read_verilog -sv \
        [file join $srcdir rsr_modes rtl cordic_rsr_modes.sv] \
        [file join $srcdir rsr_modes tmr cordic_tmr_modes.sv] \
        [file join $srcdir rsr_modes tmr tmr_voter.sv] \
        [file join $srcdir rsr_modes tmr ooc tmr_modes_clean.sv]
} elseif {$top eq "cordic_sin_tmr12_tc"} {
    read_verilog -sv \
        [file join $srcdir rtl tmr tmr_voter.sv] \
        [file join $srcdir rtl tmr cordic_sin_tmr.sv] \
        [file join $srcdir rtl dut cordic_sin_pipe.sv] \
        [file join $srcdir rtl tmr cordic_tmr12_round.sv] \
        [file join $srcdir rtl tmr cordic_sin_tmr12_tri.sv] \
        [file join $srcdir rtl tmr cordic_sin_tmr12_tc.sv]
} elseif {$top eq "cordic_sin_tmr12_tc2"} {
    read_verilog -sv \
        [file join $srcdir rtl tmr tmr_voter.sv] \
        [file join $srcdir rtl tmr cordic_sin_tmr.sv] \
        [file join $srcdir rtl dut cordic_sin_pipe.sv] \
        [file join $srcdir rtl tmr cordic_tmr12_round.sv] \
        [file join $srcdir rtl tmr cordic_sin_tmr12_tri.sv] \
        [file join $srcdir rtl tmr cordic_sin_tmr12_tc2.sv]
} else {
    error "unknown top $top"
}
if {$mode eq ""} {
    synth_design -top $top -part $part -mode out_of_context -flatten_hierarchy rebuilt
} else {
    synth_design -top $top -part $part -mode out_of_context -flatten_hierarchy rebuilt -generic MODE=$mode -generic TRIM=$trim
}
create_clock -name clk -period 10.000 [get_ports clk]
report_utilization -file [file join $out util_synth.rpt]
report_utilization -hierarchical -file [file join $out util_synth_hier.rpt]
opt_design
place_design -directive Explore
phys_opt_design -directive Explore
route_design -directive Explore
phys_opt_design -directive Explore
route_design -directive Explore
report_utilization -file [file join $out util_impl.rpt]
report_utilization -hierarchical -file [file join $out util_impl_hier.rpt]
report_timing_summary -max_paths 10 -file [file join $out timing_summary.rpt]
write_checkpoint -force [file join $out routed.dcp]
set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
set whs [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]]
puts "OOC_TMR top=$top mode=$mode wns=$wns whs=$whs"

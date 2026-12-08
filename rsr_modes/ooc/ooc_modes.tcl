# Clean production OOC Vivado 2018.3 benchmark for cordic_rsr_modes_clean / cordic_unprot_modes_clean
# P3 six-mode area flow; identical steps to ooc_clean_v4.tcl — only sources, top, and MODE generic differ
lassign $argv srcdir out threads top mode
if {$threads eq ""} { set threads 24 }
set srcdir [file normalize $srcdir]
set out    [file normalize $out]
file mkdir $out
cd $out
set_param general.maxThreads $threads
set part xc7k325tffg900-2

if {$top eq "cordic_unprot_modes_clean"} {
    read_verilog -sv \
        [file join $srcdir rsr_modes rtl cordic_rsr_modes.sv] \
        [file join $srcdir rsr_modes rtl cordic_unprot_modes.sv] \
        [file join $srcdir rsr_modes ooc modes_clean_wrappers.sv]
} else {
    read_verilog -sv \
        [file join $srcdir rsr_modes rtl cordic_rsr_modes.sv] \
        [file join $srcdir rsr_modes ooc modes_clean_wrappers.sv]
}
synth_design -top $top -part $part -mode out_of_context -flatten_hierarchy rebuilt -generic MODE=$mode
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
puts "OOC_MODES_CLEAN top=$top mode=$mode wns=$wns whs=$whs"

# Clean production OOC Vivado 2018.3 benchmark for cordic_sin_rsr_v4p_v4_clean
# Exact apples-to-apples comparison with Sc (2,425 LUT), v2 clean (2,528 LUT), v3 clean (2,366 LUT)
lassign $argv v4pdir out threads
if {$threads eq ""} { set threads 24 }
set v4pdir [file normalize $v4pdir]
set out    [file normalize $out]
file mkdir $out
cd $out
set_param general.maxThreads $threads
set part xc7k325tffg900-2

read_verilog -sv [file join $v4pdir rtl cordic_sin_rsr_v4p_v4.sv]
synth_design -top cordic_sin_rsr_v4p_v4_clean -part $part -mode out_of_context -flatten_hierarchy rebuilt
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
puts "OOC_V4_CLEAN wns=$wns whs=$whs"

# Build of one TMR12 resource-control variant.  Vivado 2018.3, non-project batch.
# Flow, directives, shell, clock constraints and pblock constraints follow
# vivado/build_cseu_tmr.tcl of the t3f TMR baseline; census/partition/board steps
# are intentionally outside this script.
#
#   vivado -mode batch -nojournal -log <out>/build.log -source vivado/build_cseu_tmr12.tcl \
#          -tclargs <repo> <out> <s|t|tc> <usr_access hex8> [threads]
lassign $argv repo out variant usr threads
if {$threads eq ""} { set threads 16 }
set repo [file normalize $repo]
set out  [file normalize $out]
file mkdir $out
cd $out
proc say {args} { puts "BUILD [join $args { }]"; flush stdout }
set part xc7k325tffg900-2

switch -- $variant {
    s  { set top cseu_tmr12s_top;  set dutfiles {rtl/tmr/cordic_sin_tmr12_s.sv} }
    t  { set top cseu_tmr12t_top;  set dutfiles {rtl/tmr/cordic_tmr12_round.sv rtl/tmr/cordic_sin_tmr12_tri.sv rtl/tmr/cordic_sin_tmr12_t.sv} }
    tc { set top cseu_tmr12tc_top; set dutfiles {rtl/tmr/cordic_tmr12_round.sv rtl/tmr/cordic_sin_tmr12_tri.sv rtl/tmr/cordic_sin_tmr12_tc.sv} }
    tc2 { set top cseu_tc2_top; set dutfiles {rtl/tmr/cordic_tmr12_round.sv rtl/tmr/cordic_sin_tmr12_tri.sv rtl/tmr/cordic_sin_tmr12_tc2.sv} }
    sc { set top cseu_sc_top; set dutfiles {rtl/tmr/cordic_tmr12_round.sv rtl/tmr/cordic_sin_tmr12_sc_core.sv rtl/tmr/cordic_sin_tmr12_sc.sv} }
    default { error "variant must be s, t, tc, tc2 or sc" }
}
set topfile "rtl/top/${top}.sv"

if {[catch {
    if {![regexp {^[0-9a-fA-F]{8}$} $usr] || $usr eq "00000000"} { error "usr_access must be 8 hex digits, not 0" }
    set_param general.maxThreads $threads
    say vivado [version -short] threads $threads usr_access $usr variant $variant top $top

    # ---- SEM 4.1, same configuration as the t3f TMR baseline ----
    file mkdir [file join $out ip]
    create_project -in_memory -part $part
    create_ip -name sem -vendor xilinx.com -library ip -version 4.1 -module_name sem_0 -dir [file join $out ip]
    set_property -dict [list CONFIG.ENABLE_INJECTION {true} CONFIG.ENABLE_CORRECTION {true} \
        CONFIG.CORRECTION_METHOD {repair} CONFIG.ENABLE_CLASSIFICATION {false} CONFIG.VALIDATE_DETECTION {false} \
        CONFIG.INJECTION_SHIM {pins} CONFIG.RETRIEVAL_SHIM {none} CONFIG.CLOCK_FREQ {100}] [get_ips sem_0]
    generate_target all [get_ips sem_0]
    synth_ip [get_ips sem_0]

    # ---- sources: same harness/SEM/UDP shell as t3f; only the DUT wrapper and top differ ----
    foreach f [list rtl/tmr/tmr_voter.sv rtl/tmr/cordic_sin_tmr.sv {*}$dutfiles \
               rtl/dut/cordic_sin_pipe.sv \
               rtl/harness/uart_rx.sv rtl/harness/uart_tx.sv \
               rtl/harness/cseu_run.sv rtl/harness/cseu_sem_bridge.sv rtl/harness/cseu_id.sv \
               rtl/harness/cseu_cmd.sv rtl/harness/cseu_harness.sv rtl/harness/cseu_eth_clk.sv \
               rtl/harness/cseu_udp_tx.sv $topfile] {
        read_verilog -sv [file join $repo $f]
    }
    read_verilog [file join $repo rtl harness sem_wrapper.v]
    foreach f {udp_eth_tx.v udp_eth_tx_gen_udp_frame.v udp_eth_tx_cal_check_sum.v eth_tx_crc.v
               gmii_to_rgmii.v udp_tx_engine.v FWFT_sync_fifo.v} {
        read_verilog [file join $repo third_party microphase net $f]
    }
    set vroot ""
    set vdir [file dirname [file normalize [info nameofexecutable]]]
    for {set i 0} {$i < 8} {incr i} {
        if {[file isdirectory [file join $vdir data ip xpm]]} { set vroot $vdir; break }
        set vdir [file dirname $vdir]
    }
    if {$vroot eq ""} { error "cannot locate Vivado XPM sources (data/ip/xpm)" }
    foreach f {xpm_fifo/hdl/xpm_fifo.sv xpm_memory/hdl/xpm_memory.sv xpm_cdc/hdl/xpm_cdc.sv} {
        set xp [file join $vroot data ip xpm $f]
        if {[file exists $xp]} { read_verilog -sv $xp } else { puts "BUILD WARN missing XPM $xp" }
    }
    if {$variant eq "sc"} {
        read_xdc [file join $repo vivado cseu_sc_top.xdc]
    } else {
        read_xdc [file join $repo vivado cseu_tmr_top.xdc]
    }
    # The shell keeps GOLDEN_FILE as a parameter.  TMR12 builds use the 12-iteration table;
    # cseu_run reads it relative to this build directory.
    file copy -force [file join $repo model golden tmr12_expected.hex] [file join $out tmr12_expected.hex]

    synth_design -top $top -part $part -flatten_hierarchy rebuilt
    if {$variant eq "sc"} {
        source [file join $repo vivado cseu_impl_sc.tcl]
    } else {
        source [file join $repo vivado cseu_impl_tmr.tcl]
    }
    report_utilization -hierarchical -file [file join $out util_synth_hier.rpt]
    opt_design
    place_design -directive Explore
    phys_opt_design -directive Explore
    set unet [get_nets -of_objects [get_pins u_harness/u_tx/tx_reg/Q]]
    if {[llength $unet] != 1} { error "uart tx net not found ([llength $unet])" }
    route_design -nets $unet
    set_property IS_ROUTE_FIXED 1 $unet
    say uart_tx_net $unet pips [llength [get_pips -quiet -of_objects $unet]]
    route_design -directive Explore
    phys_opt_design -directive Explore
    route_design -directive Explore

    report_utilization -file [file join $out util_impl.rpt]
    report_utilization -hierarchical -file [file join $out util_impl_hier.rpt]
    report_timing_summary -max_paths 10 -file [file join $out timing_summary.rpt]
    report_drc -file [file join $out drc.rpt]
    report_methodology -file [file join $out methodology.rpt]
    report_clock_interaction -file [file join $out clock_interaction.rpt]
    report_cdc -file [file join $out cdc.rpt]
    set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
    set whs [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]]
    say wns $wns whs $whs

    set_property BITSTREAM.CONFIG.USR_ACCESS 0x$usr [current_design]
    set_property BITSTREAM.SEU.ESSENTIALBITS YES [current_design]
    write_checkpoint -force [file join $out ${top}_routed.dcp]
    write_bitstream -force [file join $out ${top}.bit]
    say files [glob -nocomplain -tails -directory $out ${top}*]
} err]} {
    say done FAIL [string map {"\n" " | "} $err]
    exit 1
}
# The region check runs after the bitstream is written, so that an error in the check script itself
# cannot cost the bitstream.  Its own result line is "BUILD region_check ok|FAIL <msg>".
if {[catch {
    if {$variant eq "sc"} {
        source [file join $repo vivado region_check_scp2.tcl]
        region_check_scp2 $out
    } else {
        source [file join $repo vivado region_check_tmr12.tcl]
        region_check_tmr12 $out $variant
    }
} err]} {
    say region_check FAIL [string map {"\n" " | "} $err]
} else {
    say region_check ok
}
say done ok

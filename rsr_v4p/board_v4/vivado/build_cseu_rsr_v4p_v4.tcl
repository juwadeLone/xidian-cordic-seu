# Full-board Vivado 2018.3 non-project batch build for RSR-v4P v4.
# Reads harness / XDC / microphase UDP stack read-only from <ref_repo>; writes all outputs under <out>.
# Usage:
#   vivado -mode batch -nojournal -log <out>/build.log -source build_cseu_rsr_v4p_v4.tcl \
#          -tclargs <ref_repo> <v4p_dir> <out> <usr_access hex8> [threads]
lassign $argv repo v4pdir out usr threads
if {$threads eq ""} { set threads 24 }
set repo   [file normalize $repo]
set v4pdir [file normalize $v4pdir]
set out    [file normalize $out]
file mkdir $out
cd $out
proc say {args} { puts "BUILD [join $args { }]"; flush stdout }
set part xc7k325tffg900-2

if {[catch {
    if {![regexp {^[0-9a-fA-F]{8}$} $usr] || $usr eq "00000000"} { error "usr_access must be 8 hex digits, not 0" }
    set_param general.maxThreads $threads
    say vivado [version -short] threads $threads usr_access $usr top cseu_rsr_top_v4p_v4

    # ---- SEM 4.1 (identical to v3.2 / Sc-D / v4P-v1 / v4P-v2 / v4P-v3 board builds) ----
    file mkdir [file join $out ip]
    create_project -in_memory -part $part
    create_ip -name sem -vendor xilinx.com -library ip -version 4.1 -module_name sem_0 -dir [file join $out ip]
    set_property -dict [list CONFIG.ENABLE_INJECTION {true} CONFIG.ENABLE_CORRECTION {true} \
        CONFIG.CORRECTION_METHOD {repair} CONFIG.ENABLE_CLASSIFICATION {false} CONFIG.VALIDATE_DETECTION {false} \
        CONFIG.INJECTION_SHIM {pins} CONFIG.RETRIEVAL_SHIM {none} CONFIG.CLOCK_FREQ {100}] [get_ips sem_0]
    generate_target all [get_ips sem_0]
    synth_ip [get_ips sem_0]

    # ---- RSR-v4P v4 DUT + Board Top ----
    read_verilog -sv [file join $v4pdir rtl cordic_sin_rsr_v4p_v4.sv]
    read_verilog -sv [file join $v4pdir board_v4 rtl cseu_rsr_top_v4p_v4.sv]

    # ---- Unmodified v3.2 Harness + SEM wrapper + Microphase UDP/RGMII TX ----
    foreach f {rtl/harness/uart_rx.sv rtl/harness/uart_tx.sv
               rtl/harness_rsr/cseu_run_rsr.sv rtl/harness/cseu_sem_bridge.sv rtl/harness/cseu_id.sv
               rtl/harness_rsr/cseu_cmd_rsr_v32.sv rtl/harness_rsr/cseu_harness_rsr_v32.sv rtl/harness/cseu_eth_clk.sv
               rtl/harness/cseu_udp_tx.sv} {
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
    read_xdc [file join $repo vivado cseu_top.xdc]

    synth_design -top cseu_rsr_top_v4p_v4 -part $part -flatten_hierarchy rebuilt
    source [file join $repo vivado cseu_impl.tcl]
    report_utilization -hierarchical -file [file join $out util_synth_hier.rpt]
    opt_design
    place_design -directive Explore
    phys_opt_design -directive Explore

    # Pre-route & lock UART TX net (D069)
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
    report_utilization -cells [get_cells u_dut] -file [file join $out util_dut.rpt]
    set dl ""
    set fh [open [file join $out util_impl_hier.rpt] r]
    foreach ln [split [read $fh] "\n"] {
        set f {}
        foreach x [split $ln |] { lappend f [string trim $x] }
        if {[lindex $f 1] eq "u_dut"} { set dl [lrange $f 2 6]; break }
    }
    close $fh
    if {$dl eq ""} {
        say dut_luts none
    } else {
        say dut_luts module [lindex $dl 0] total [lindex $dl 1] logic [lindex $dl 2] lutram [lindex $dl 3] srl [lindex $dl 4]
    }
    say dut_lut6_2 [llength [get_cells -hierarchical -quiet -filter {NAME =~ u_dut/* && REF_NAME == LUT6_2}]]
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
    write_checkpoint -force [file join $out cseu_rsr_top_v4p_v4_routed.dcp]
    write_bitstream -force [file join $out cseu_rsr_top_v4p_v4.bit]
    say files [glob -nocomplain -tails -directory $out cseu_rsr_top_v4p_v4.*]
} err]} {
    say done FAIL [string map {"\n" " | "} $err]
    exit 1
}
if {[catch {
    source [file join $v4pdir board_v4 vivado region_check_rsr_v4p_v4.tcl]
    region_check $out
} err]} {
    say region_check FAIL [string map {"\n" " | "} $err]
} else {
    say region_check ok
}
say done ok

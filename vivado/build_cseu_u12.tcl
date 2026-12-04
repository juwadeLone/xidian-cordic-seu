# Build of the unprotected 12-stage baseline board design (scheme docs/protection_prestudy/12级无防护基线方案_v0.md
# section 3).  Derived from vivado/build_cseu.tcl (the build3 / c5e10004 flow of the 13-stage C1 baseline) with
# three changes only: the DUT sources (rtl/dut/cordic_sin_u12.sv instead of cordic_sin_c1.sv), the top
# (rtl/top/cseu_u12_top.sv = cseu_top with that DUT and DUT_LATENCY 14) and the golden table
# (model/golden/tmr12_expected.hex).  Same SEM 4.1 IP, constraints (vivado/cseu_top.xdc: pb_dut = clock region
# X0Y1), post-synthesis constraints (vivado/cseu_impl.tcl), strategy and region check (vivado/region_check.tcl).
#
#   vivado -mode batch -nojournal -log <out>/build.log -source vivado/build_cseu_u12.tcl \
#          -tclargs <repo> <out> <usr_access hex8> [threads]
#
# Steps: SEM 4.1 IP (the taes configuration) -> synth cseu_u12_top -> post-synthesis constraints
# (vivado/cseu_impl.tcl, D016) -> opt / place / route -> reports ->
# bitstream with USR_ACCESS and the essential-bit file (.ebd) -> routed checkpoint -> region check.
# Lines "BUILD <key> <value>" summarise; the last is "BUILD done ok" or "BUILD done FAIL <msg>".
lassign $argv repo out usr threads
if {$threads eq ""} { set threads 8 }
set repo [file normalize $repo]
set out  [file normalize $out]
file mkdir $out
cd $out
proc say {args} { puts "BUILD [join $args { }]"; flush stdout }
set part xc7k325tffg900-2

if {[catch {
    if {![regexp {^[0-9a-fA-F]{8}$} $usr] || $usr eq "00000000"} { error "usr_access must be 8 hex digits, not 0" }
    set_param general.maxThreads $threads
    say vivado [version -short] threads $threads usr_access $usr

    # the golden table is read by $readmemh relative to the working directory
    file copy -force [file join $repo model golden tmr12_expected.hex] [file join $out tmr12_expected.hex]

    # ---- SEM 4.1, same configuration as the taes builds (task 20261109-lab-env, SEM_PROBE done ok) ----
    file mkdir [file join $out ip]
    create_project -in_memory -part $part
    create_ip -name sem -vendor xilinx.com -library ip -version 4.1 -module_name sem_0 -dir [file join $out ip]
    set_property -dict [list CONFIG.ENABLE_INJECTION {true} CONFIG.ENABLE_CORRECTION {true} \
        CONFIG.CORRECTION_METHOD {repair} CONFIG.ENABLE_CLASSIFICATION {false} CONFIG.VALIDATE_DETECTION {false} \
        CONFIG.INJECTION_SHIM {pins} CONFIG.RETRIEVAL_SHIM {none} CONFIG.CLOCK_FREQ {100}] [get_ips sem_0]
    generate_target all [get_ips sem_0]
    synth_ip [get_ips sem_0]

    # ---- sources ----
    foreach f {rtl/dut/cordic_sin_pipe.sv rtl/dut/cordic_sin_u12.sv rtl/harness/uart_rx.sv rtl/harness/uart_tx.sv
               rtl/harness/cseu_run.sv rtl/harness/cseu_sem_bridge.sv rtl/harness/cseu_id.sv
               rtl/harness/cseu_cmd.sv rtl/harness/cseu_harness.sv rtl/harness/cseu_eth_clk.sv
               rtl/harness/cseu_udp_tx.sv rtl/top/cseu_u12_top.sv} {
        read_verilog -sv [file join $repo $f]
    }
    read_verilog [file join $repo rtl harness sem_wrapper.v]
    # microphase UDP->Ethernet TX chain (task 20261109-lab-udp1 §1.1; byte-identical copies)
    foreach f {udp_eth_tx.v udp_eth_tx_gen_udp_frame.v udp_eth_tx_cal_check_sum.v eth_tx_crc.v
               gmii_to_rgmii.v udp_tx_engine.v FWFT_sync_fifo.v} {
        read_verilog [file join $repo third_party microphase net $f]
    }
    # xpm_fifo_sync inside FWFT_sync_fifo: Vivado does not auto-resolve XPMs in this
    # non-project flow (Synth 8-439), so read the Xilinx XPM sources, the same files
    # sim/run_udp_tb.sh compiles for xsim.  The install root is found by walking up
    # from the executable until data/ip/xpm exists (the binary may sit in bin/unwrapped).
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

    synth_design -top cseu_u12_top -part $part -flatten_hierarchy rebuilt
    # post-synthesis constraints: harness pblock, MMCM site, clock-domain crossings (D016)
    source [file join $repo vivado cseu_impl.tcl]
    report_utilization -hierarchical -file [file join $out util_synth_hier.rpt]
    opt_design
    place_design
    route_design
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
    write_checkpoint -force [file join $out cseu_u12_top_routed.dcp]
    write_bitstream -force [file join $out cseu_u12_top.bit]
    say files [glob -nocomplain -tails -directory $out cseu_u12_top.*]
} err]} {
    say done FAIL [string map {"\n" " | "} $err]
    exit 1
}
# The region check runs after the bitstream is written, so that an error in the check script itself
# cannot cost the bitstream.  Its own result line is "BUILD region_check ok|FAIL <msg>".
if {[catch {
    source [file join $repo vivado region_check.tcl]
    region_check $out
} err]} {
    say region_check FAIL [string map {"\n" " | "} $err]
} else {
    say region_check ok
}
say done ok

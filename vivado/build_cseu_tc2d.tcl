# Build of the Tc2-D diagnostic board design (task 20261121-tmr-d1).  Vivado 2018.3,
# non-project batch.  Everything is written under <out>; nothing in the repository changes.
#
#   vivado -mode batch -nojournal -log <out>/build.log -source vivado/build_cseu_tc2d.tcl \
#          -tclargs <repo> <out> <usr_access hex8> [threads]
#
# Same flow as vivado/build_cseu_tmr.tcl (frozen, not modified): SEM 4.1 IP (the taes
# configuration) -> synth cseu_tc2d_top -> post-synthesis constraints
# (vivado/cseu_impl_tc2d.tcl: four TMR pblocks pb_dut_a/b/c + pb_tmr_vot + the observer
# pblock pb_tmr_diag at X1Y6, harness pblock narrowed to rows 2-4, UART/MMCM/CDC as
# before) -> opt / place / phys_opt / uart_tx pre-route / route -> reports -> bitstream
# with USR_ACCESS c5e3d001 and the essential-bit file (.ebd) -> routed checkpoint ->
# region check (vivado/region_check_tc2d.tcl: per-domain columns, voter region,
# observer containment, cross-domain routing).
# The golden table is needed by cseu_run ($readmemh, relative to the working directory).
# Lines "BUILD <key> <value>" summarise; the last is "BUILD done ok" or "BUILD done FAIL <msg>".
lassign $argv repo out usr threads
if {$threads eq ""} { set threads 16 }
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
    # cordic_sin_tmr_diag instantiates the frozen cordic_sin_iter (rtl/dut/cordic_sin_pipe.sv)
    # and cordic_tmr_fold (rtl/tmr/cordic_sin_tmr.sv, kept for the fold module); the
    # C1/pipe/tmr top modules in those files are unused and synthesize away.
    foreach f {rtl/tmr/tmr_voter.sv rtl/tmr/cordic_tmr12_round.sv rtl/tmr/cordic_tmr_obs.sv rtl/tmr/cordic_sin_tmr.sv
               rtl/tmr/cordic_sin_tmr12_tc2_diag.sv rtl/tmr/cordic_sin_tc2d.sv
               rtl/dut/cordic_sin_pipe.sv
               rtl/harness/uart_rx.sv rtl/harness/uart_tx.sv
               rtl/harness/cseu_run.sv rtl/harness/cseu_sem_bridge.sv rtl/harness/cseu_id.sv
               rtl/harness/cseu_cmd_tmrd.sv rtl/harness/cseu_harness_tmrd.sv rtl/harness/cseu_eth_clk.sv
               rtl/harness/cseu_udp_tx.sv rtl/top/cseu_tc2d_top.sv} {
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
    read_xdc [file join $repo vivado cseu_tc2d_top.xdc]
    # the golden table is read by $readmemh relative to the working directory
    file copy -force [file join $repo model golden tmr12_expected.hex] [file join $out tmr12_expected.hex]

    synth_design -top cseu_tc2d_top -part $part -flatten_hierarchy rebuilt -include_dirs [file join $repo rtl tmr]
    # post-synthesis constraints: four TMR pblocks, harness pblock (rows 2-4), MMCM site,
    # clock-domain crossings (D016/D017, adapted for the TMR regions)
    source [file join $repo vivado cseu_impl_tc2d.tcl]
    report_utilization -hierarchical -file [file join $out util_synth_hier.rpt]
    opt_design
    # D067 flow (G6R3): Explore directives on all three implementation steps.
    place_design -directive Explore
    phys_opt_design -directive Explore
    # D069 UART TX fix (unchanged): pre-route the net while its FF is pinned at
    # SLICE_X1Y100/BFF and lock it, so the global router cannot push it into DUT
    # frame columns (rsr g6/g6r/g6r2 census FAIL on u_harness/u_tx/uart_tx_o).
    set unet [get_nets -of_objects [get_pins u_harness/u_tx/tx_reg/Q]]
    if {[llength $unet] != 1} { error "uart tx net not found ([llength $unet])" }
    route_design -nets $unet
    set_property IS_ROUTE_FIXED 1 $unet
    say uart_tx_net $unet pips [llength [get_pips -quiet -of_objects $unet]]
    route_design -directive Explore
    # D087 (G6R2 precedent, same as build_cseu_rsr_v1.tcl): post-route phys_opt + route
    # retry.  t3c routed WNS -1.434 ns on gen_dom[i]->gen_dom[j] cross-domain cones; a
    # second phys_opt/route pass may recover part of it before any RTL voter-registering
    # (t3e) is needed.  RTL and constraints are unchanged; this only re-optimizes the
    # already-placed/routed design.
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
    write_checkpoint -force [file join $out cseu_tc2d_top_routed.dcp]
    write_bitstream -force [file join $out cseu_tc2d_top.bit]
    say files [glob -nocomplain -tails -directory $out cseu_tc2d_top.*]
} err]} {
    say done FAIL [string map {"\n" " | "} $err]
    exit 1
}
# The region check runs after the bitstream is written, so that an error in the check script itself
# cannot cost the bitstream.  Its own result line is "BUILD region_check ok|FAIL <msg>".
if {[catch {
    source [file join $repo vivado region_check_tc2d.tcl]
    region_check_tc2d $out
} err]} {
    say region_check FAIL [string map {"\n" " | "} $err]
} else {
    say region_check ok
}
say done ok

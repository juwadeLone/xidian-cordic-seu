# Parameterized board build of the multi-mode CORDIC SEU harnesses (Stage F1).
# Vivado 2018.3, non-project batch.  Everything is written under <out>; nothing in
# the repositories changes.
#
#   vivado -mode batch -nojournal -log <out>/build.log \
#          -source vivado/build_modes.tcl \
#          -tclargs <repo> <arch> <mode> <out_dir> <usr_access> <stim_dir> [threads] [ref_export]
#
#   repo       : worktree root containing rsr_modes/ (kernals/board RTL), rtl/,
#                vivado/, third_party/microphase/net
#   arch       : unp | rsr | tmr | tmrd
#   mode       : CR | CV | LR | LV | HR | HV
#                ROM_AW/ROM_DEPTH are derived automatically: LR -> 16/49152,
#                all others -> 15/32768 (matches gen_mode_stim.py).
#   out_dir    : build output directory (created)
#   usr_access : 8 hex digits, not 0
#   stim_dir   : directory holding <mode_lower>_vec_rom.hex (copied into <out>)
#   threads    : optional, default 24
#   ref_export : optional fallback root for sources that only exist in the
#                xidian-cordic-seu-export repo (cseu_cmd_tmrd.sv,
#                cseu_tmr_top.xdc, cseu_tc2d_top.xdc, cseu_impl_*.tcl); every
#                source is taken from <repo> first, then <ref_export>.
#
# MODE is bound as a 16-bit hex literal ("HV" == 16'h4856); VEC_ROM_FILE as the
# bare file name; ROM_AW/ROM_DEPTH/TRIM=1 (tmr/tmrd) as integer generics.
#
# Flow follows vivado/build_cseu_tc2d.tcl / build_cseu_rsr_v4p_v4.tcl: SEM 4.1 IP
# (taes configuration) -> read sources -> synth_design -> post-synthesis pblock /
# placement constraints -> opt / place / phys_opt -> UART TX pre-route + lock
# (D069) -> route -> post-route phys_opt + route (D087) -> reports -> bitstream
# (USR_ACCESS + essential bits) -> routed checkpoint -> region check ->
# xdomain_full_tmr gate (tmr/tmrd only; build FAILs on FULL_XDOMAIN_NETS != 0).
# Lines "BUILD <key> <value>" summarise; the last is "BUILD done ok" or
# "BUILD done FAIL <msg>".
lassign $argv repo arch mode out usr stim threads refexp pdir_arg rdir_arg
if {[llength $argv] < 6} { error "usage: build_modes.tcl <repo> <arch> <mode> <out_dir> <usr_access> <stim_dir> [threads] [ref_export] [pdir] [rdir]" }
if {$threads eq ""} { set threads 24 }
set pdir [expr {$pdir_arg eq "" ? "Explore" : $pdir_arg}]
set rdir [expr {$rdir_arg eq "" ? "Explore" : $rdir_arg}]

set repo [file normalize $repo]
set M    [file join $repo rsr_modes]
set B    [file join $M board]
set here [file join $B vivado]
if {![file isdirectory $here]} { error "not a modes repo: $repo (missing $here)" }
if {$refexp ne ""} { set refexp [file normalize $refexp] }

# repo-relative source resolution: <repo> first, then <ref_export>.
proc rsrc {rel} {
    global repo refexp
    set p [file join $repo $rel]
    if {[file exists $p]} { return $p }
    if {$refexp ne ""} {
        set q [file join $refexp $rel]
        if {[file exists $q]} { return $q }
    }
    error "missing source $rel (not under $repo or ref_export '$refexp')"
}

set out [file normalize $out]
file mkdir $out
cd $out
proc say {args} { puts "BUILD [join $args { }]"; flush stdout }
set part xc7k325tffg900-2

# ---- per-mode configuration ----
set modehex [dict create CR 16'h4352 CV 16'h4356 LR 16'h4c52 LV 16'h4c56 HR 16'h4852 HV 16'h4856]
if {![dict exists $modehex $mode]} { error "unknown mode '$mode' (want CR CV LR LV HR HV)" }
set mh [dict get $modehex $mode]
set ml [string tolower $mode]
set vecrom "${ml}_vec_rom.hex"
# ROM geometry mirrors gen_mode_stim.py: LR needs 16 address bits / 49,152 deep.
if {$mode eq "LR"} { set romaw 16; set romdepth 49152 } else { set romaw 15; set romdepth 32768 }
set stimsrc [file join $stim $vecrom]
if {![file exists $stimsrc]} { error "vector ROM not found: $stimsrc" }

# common harness / shell sources (repo rtl/harness; export fallback for tmrd cmd)
set srch {rtl/harness/uart_rx.sv rtl/harness/uart_tx.sv rtl/harness/cseu_id.sv \
          rtl/harness/cseu_sem_bridge.sv rtl/harness/cseu_udp_tx.sv rtl/harness/cseu_eth_clk.sv}
set micro {udp_eth_tx.v udp_eth_tx_gen_udp_frame.v udp_eth_tx_cal_check_sum.v eth_tx_crc.v \
           gmii_to_rgmii.v udp_tx_engine.v FWFT_sync_fifo.v}
set xpmf  {xpm_fifo/hdl/xpm_fifo.sv xpm_memory/hdl/xpm_memory.sv xpm_cdc/hdl/xpm_cdc.sv}

switch -- $arch {
    unp {
        set top cseu_unp_modes_top
        set xdc vivado/cseu_top.xdc
        set impltcl vivado/cseu_impl_rsr_52c18354e.tcl
        set rcs   [file join $here region_check_unp_modes.tcl]
        set rcp   region_check_unp_modes
        set dutf  [list [file join $M rtl cordic_unprot_modes.sv] \
                       [file join $M rtl cordic_rsr_modes.sv]]
        set harness cseu_harness_unp_modes
        set cmdf  rtl/harness/cseu_cmd.sv
        set topf  rsr_modes/board/rtl/cseu_unp_modes_top.sv
        set trimgen 0
        set xdom 0
    }
    rsr {
        set top cseu_rsr_modes_top
        set xdc vivado/cseu_top.xdc
        set impltcl vivado/cseu_impl_rsr_52c18354e.tcl
        set rcs   [file join $here region_check_rsr_modes.tcl]
        set rcp   region_check_rsr_modes
        set dutf  [list [file join $M rtl cordic_rsr_modes.sv]]
        set harness cseu_harness_rsr_modes
        set cmdf  rtl/harness_rsr/cseu_cmd_rsr_v32.sv
        set topf  rsr_modes/board/rtl/cseu_rsr_modes_top.sv
        set trimgen 0
        set xdom 0
    }
    tmr {
        set top cseu_tmr_modes_top
        set xdc vivado/cseu_tmr_top.xdc
        set impltcl rsr_modes/board/vivado/cseu_impl_tmr_modes.tcl
        set rcs   [file join $here region_check_tmrd_modes.tcl]
        set rcp   region_check_tmrd_modes
        set dutf  [list [file join $M tmr cordic_tmr_modes.sv] \
                       [file join $M tmr tmr_voter.sv] \
                       [file join $M rtl cordic_rsr_modes.sv]]
        set harness cseu_harness_unp_modes
        set cmdf  rtl/harness/cseu_cmd.sv
        set topf  rsr_modes/board/rtl/cseu_tmr_modes_top.sv
        set trimgen 1
        set xdom 1
    }
    tmrd {
        set top cseu_tmrd_modes_top
        set xdc vivado/cseu_tc2d_top.xdc
        set impltcl vivado/cseu_impl_tc2d.tcl
        set rcs   [file join $here region_check_tmrd_modes.tcl]
        set rcp   region_check_tmrd_modes
        set dutf  [list [file join $M tmr cordic_tmr_modes.sv] \
                       [file join $M tmr tmr_voter.sv] \
                       [file join $M rtl cordic_rsr_modes.sv] \
                       [file join $B rtl cordic_tmr_modes_diag.sv] \
                       [file join $B rtl cordic_tmr_obs.sv]]
        set harness cseu_harness_tmrd_modes
        set cmdf  rtl/harness/cseu_cmd_tmrd.sv
        set topf  rsr_modes/board/rtl/cseu_tmrd_modes_top.sv
        set trimgen 1
        set xdom 1
    }
    default { error "arch must be unp, rsr, tmr or tmrd" }
}

if {[catch {
    if {![regexp {^[0-9a-fA-F]{8}$} $usr] || $usr eq "00000000"} { error "usr_access must be 8 hex digits, not 0" }
    set_param general.maxThreads $threads
    say vivado [version -short] threads $threads usr_access $usr arch $arch mode $mode top $top
    say rom_geometry ROM_AW=$romaw ROM_DEPTH=$romdepth

    # ---- SEM 4.1, same configuration as build_cseu_tc2d.tcl / build_cseu_rsr_v4p_v4.tcl ----
    file mkdir [file join $out ip]
    create_project -in_memory -part $part
    create_ip -name sem -vendor xilinx.com -library ip -version 4.1 -module_name sem_0 -dir [file join $out ip]
    set_property -dict [list CONFIG.ENABLE_INJECTION {true} CONFIG.ENABLE_CORRECTION {true} \
        CONFIG.CORRECTION_METHOD {repair} CONFIG.ENABLE_CLASSIFICATION {false} CONFIG.VALIDATE_DETECTION {false} \
        CONFIG.INJECTION_SHIM {pins} CONFIG.RETRIEVAL_SHIM {none} CONFIG.CLOCK_FREQ {100}] [get_ips sem_0]
    generate_target all [get_ips sem_0]
    synth_ip [get_ips sem_0]

    # ---- sources ----
    foreach f $dutf { read_verilog -sv $f }
    foreach f [list [file join $B rtl cseu_run_modes.sv] \
                   [file join $B rtl ${harness}.sv] [rsrc $cmdf] [rsrc $topf]] {
        read_verilog -sv $f
    }
    foreach f $srch { read_verilog -sv [rsrc $f] }
    read_verilog [rsrc rtl/harness/sem_wrapper.v]
    # microphase UDP->Ethernet TX chain (repo third_party copy)
    foreach f $micro { read_verilog [file join $repo third_party microphase net $f] }
    set vroot ""
    set vdir [file dirname [file normalize [info nameofexecutable]]]
    for {set i 0} {$i < 8} {incr i} {
        if {[file isdirectory [file join $vdir data ip xpm]]} { set vroot $vdir; break }
        set vdir [file dirname $vdir]
    }
    if {$vroot eq ""} { error "cannot locate Vivado XPM sources (data/ip/xpm)" }
    foreach f $xpmf {
        set xp [file join $vroot data ip xpm $f]
        if {[file exists $xp]} { read_verilog -sv $xp } else { puts "BUILD WARN missing XPM $xp" }
    }
    read_xdc [rsrc $xdc]
    # cseu_run_modes reads the vector ROM by $readmemh relative to the working dir
    file copy -force $stimsrc [file join $out $vecrom]

    # MODE bound as a 16-bit hex literal; VEC_ROM_FILE bare name; ROM_AW/ROM_DEPTH
    # auto-derived; TRIM=1 for the TMR builds.
    set gens [list "MODE=$mh" "VEC_ROM_FILE=$vecrom" "ROM_AW=$romaw" "ROM_DEPTH=$romdepth"]
    if {$trimgen} { lappend gens "TRIM=1" }
    say synth_generics $gens
    synth_design -top $top -part $part -flatten_hierarchy rebuilt \
        -include_dirs [list [file join $B rtl] [file join $M rtl] [file join $M tmr]] \
        -generic $gens
    source [rsrc $impltcl]
    report_utilization -hierarchical -file [file join $out util_synth_hier.rpt]
    opt_design
    # Re-contain any non-DUT fabric cells created/cloned by opt_design inside pb_harness
    proc recontain_harness {} {
        set pb [get_pblocks -quiet pb_harness]
        if {$pb eq ""} { return }
        set orphan {}
        foreach c [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && PRIMITIVE_LEVEL != INTERNAL && NAME !~ u_dut/* && PBLOCK == ""}] {
            set g [get_property PRIMITIVE_GROUP $c]
            if {$g in {IO CLK OTHERS}} { continue }
            lappend orphan $c
        }
        if {[llength $orphan] > 0} {
            add_cells_to_pblock $pb $orphan
            say pb_harness_recontained [llength $orphan]
        }
    }
    recontain_harness
    # D067 flow (G6R3): Explore directives on all three implementation steps.
    place_design -directive $pdir
    phys_opt_design -directive Explore
    recontain_harness
    # D069 UART TX fix: pre-route the net while its FF is pinned at
    # SLICE_X1Y100/BFF and lock it, so the global router cannot push it into DUT
    # frame columns.
    set unet [get_nets -of_objects [get_pins u_harness/u_tx/tx_reg/Q]]
    if {[llength $unet] != 1} { error "uart tx net not found ([llength $unet])" }
    route_design -nets $unet
    set_property IS_ROUTE_FIXED 1 $unet
    say uart_tx_net $unet pips [llength [get_pips -quiet -of_objects $unet]]
    route_design -directive $rdir
    # D087 (G6R2 precedent): post-route phys_opt + route retry.
    phys_opt_design -directive Explore
    recontain_harness
    route_design -directive $rdir
    report_utilization -file [file join $out util_impl.rpt]
    report_utilization -hierarchical -file [file join $out util_impl_hier.rpt]
    report_utilization -cells [get_cells u_dut] -hierarchical -file [file join $out util_dut.rpt]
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
# The region check runs after the bitstream is written, so that an error in the
# check script itself cannot cost the bitstream.  For tmr/tmrd the full-chip
# cross-domain audit runs on the still-open routed design and FAILS the build
# when any non-voter net spans >= 2 TMR domains.
set xdom_rc 0
if {$xdom} {
    if {[catch {
        source [file join $here xdomain_full_tmr.tcl]
        set xdom_rc [xdomain_full_tmr_check [file join $out xdomain_full_tmr.txt]]
    } err]} {
        say xdomain FAIL [string map {"\n" " | "} $err]
        say done FAIL xdomain_check_error
        exit 1
    }
    if {$xdom_rc != 0} {
        say xdomain FAIL nets=$xdom_rc
        say done FAIL FULL_XDOMAIN_NETS=$xdom_rc
        exit 1
    }
    say xdomain ok
}
if {[catch {
    source $rcs
    $rcp $out
} err]} {
    say region_check FAIL [string map {"\n" " | "} $err]
} else {
    say region_check ok
}
say done ok

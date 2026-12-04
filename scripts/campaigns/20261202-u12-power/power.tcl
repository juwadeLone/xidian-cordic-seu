# Task 20261202-u12-power: power.tcl of task 20261201-lab-power-v4tc2 (run2, D186/D187) with kind unp12 added
# (scheme docs/protection_prestudy/12级无防护基线方案_v0.md section 6); rules of unp / tc2 / rsr unchanged.
# Original header -- Task 20261201-lab-power-v4tc2 (power check, scheme docs/protection_prestudy/功耗核验方案_v0.md): Vivado 2018.3
# batch script, read-only on the routed full-board checkpoints (nothing is written back to any .dcp).
#
#   vivado -mode batch -source power.tcl -tclargs A <kind> <dcp> <outdir> <netlist.v>
#   vivado -mode batch -source power.tcl -tclargs B <kind> <dcp> <outdir> <saif_S1> <saif_S2>
#
# kind: unp | unp12 | tc2 | rsr.  Every line meant for the runner starts with "PWR ".
# unp12: same pin table as unp; the pin lopt is expected exactly when the environment variable PWR_LOPT is 1
# (set by run_u12_power.sh from its pin query, which has checked that lopt's flat net is phy_rst_b_o_OBUF driven
# by por_cnt_reg[15]/Q, i.e. the unp case of pin query 20261201-lab-power-pinq run2); 0 = no lopt pin.
#
# Mode A (scheme section 3, step A; reference only): set the activity of every u_dut input pin explicitly, by exact
#   pin name (no wildcard).  Any u_dut input pin that is not in the table below, or a table pin that is missing,
#   stops the script (exit 2).  Each pin, its net(s) and the values set go to <outdir>/pins.tsv;
#   report_switching_activity of those nets to <outdir>/pins_activity.rpt.  Then the reports below, then the
#   functional-simulation netlist of u_dut: write_verilog -mode funcsim -cell u_dut <netlist.v>.
# Mode B (step B, main evidence): for S1 and S2 separately, open the checkpoint, read_saif -strip_path tb (the
#   bench's SAIF scope is tb/u_dut), record the counts below, then the reports below.
#
# Reports (each mode, each case), in <outdir>[/S<n>]:
#   power_full.rpt  report_power -hierarchical_depth 3 (text)   power_full.xml  same, -format xml
#   power_full.rpx  report_power -rpx (for the GUI)
#   power_zero.rpt  the same design after the activity of every u_dut signal net (TYPE == SIGNAL, name u_dut/*) is
#                   set to static probability 0 / toggle rate 0 (u_dut/lopt, part of the harness reset net, is set
#                   back to 1 / 0 first, unp and rsr only).  The difference full - zero of the chip-level
#                   On-Chip rows (Signals, Slice Logic, Clocks) is the split of u_dut's activity-dependent power;
#                   what u_dut still draws in power_zero.rpt is its clock-related remainder.  Text report_power
#                   gives u_dut only as one total (column "Power"), hence this split; it is a method of this card,
#                   approximate where u_dut port nets reach into the harness (recorded, not corrected).
# Power units: set_units -power mW (finer than the default W text); if the command fails the reports stay in W and
#   the parser reads the unit from the table headers.
set mode   [lindex $argv 0]
set kind   [lindex $argv 1]
set dcp    [lindex $argv 2]
set outdir [lindex $argv 3]
file mkdir $outdir

proc pwr {args} { puts "PWR [join $args { }]" }

# u_dut input pins of each kind and their activity (static probability, toggle rate in % of the clock); clk is the
# clock (defined by the build constraints, not set here).  i_dwell = 16 (board RSR_CFG dwell 16), bit by bit.
# Pins added by opt_design (pin query 20261201-lab-power-pinq run2, lab 5fa47b1f):
#   unp, rsr: lopt = por_cnt_reg[15]/Q (net phy_rst_b_o_OBUF); the harness drives u_dut/rst from it through a LUT1
#             inverter (u_eth_clk/u_mmcm_i_1, INIT 2'h1), so lopt == ~rst.  rst is constant 0 here -> lopt constant 1.
#   tc2:      clk_repN_alias = u_bufg_replica/O (net clk_repN, from sysclk_IBUF), the same clock one BUFG before clk;
#             it clocks 2 flip-flops in u_dut.  A clock, not set here.
proc rule {kind base idx} {
    if {$base eq "lopt" && ($kind eq "unp" || $kind eq "rsr" || $kind eq "unp12")} { return {1.0 0.0 const1_not_rst} }
    if {$base eq "clk_repN_alias" && $kind eq "tc2"} { return clock }
    switch -- $base {
        clk     { return clock }
        rst     { return {0.0 0.0 const0} }
        ce      { return {1.0 0.0 const1} }
        i_valid { return {1.0 0.0 const1} }
        i_phase { return {0.5 50.0 data} }
    }
    if {$kind ne "rsr"} { return "" }
    switch -- $base {
        i_rsr_en     { return {1.0 0.0 const1} }
        i_clear      { return {0.0 0.0 const0} }
        i_force_load { return {0.0 0.0 const0} }
        i_force_mask { return {0.0 0.0 const0} }
        i_dwell {
            if {(16 >> $idx) & 1} { return {1.0 0.0 const1} } else { return {0.0 0.0 const0} }
        }
    }
    return ""
}
# expected number of u_dut input pins per base name
proc expected_pins {kind} {
    set e [dict create clk 1 rst 1 ce 1 i_valid 1 i_phase 12]
    if {$kind eq "unp" || $kind eq "rsr"} { dict set e lopt 1 }
    if {$kind eq "tc2"} { dict set e clk_repN_alias 1 }
    if {$kind eq "unp12" && [info exists ::env(PWR_LOPT)] && $::env(PWR_LOPT) eq "1"} { dict set e lopt 1 }
    if {$kind eq "rsr"} {
        dict set e i_rsr_en 1; dict set e i_clear 1; dict set e i_force_load 1
        dict set e i_force_mask 13; dict set e i_dwell 8
    }
    return $e
}

proc units_mw {} {
    if {[catch {set_units -power mW} e]} { pwr units W set_units_failed [string map {"\n" " "} $e] } else { pwr units mW }
}

proc dut_nets {} {
    return [get_nets -quiet -hierarchical -filter {NAME =~ "u_dut/*" && TYPE == "SIGNAL"}]
}

proc reports {tag dir} {
    report_power -hierarchical_depth 3 -file $dir/power_full.rpt
    if {[catch {report_power -hierarchical_depth 3 -format xml -file $dir/power_full.xml} e]} { pwr $tag xml_failed [string map {"\n" " "} $e] }
    if {[catch {report_power -rpx $dir/power_full.rpx} e]} { pwr $tag rpx_failed [string map {"\n" " "} $e] }
    set nets [dut_nets]
    set_switching_activity -static_probability 0.0 -toggle_rate 0.0 $nets
    # unp / rsr: u_dut/lopt is a segment of the harness reset net (por_cnt_reg[15]/Q, == ~rst).  Zeroing it would
    # put the harness into reset for the zero report, so it goes back to its operating value (1, no toggles)
    # before power_zero.rpt; activity is per flat net, so this covers every segment of that net.
    set lp [get_nets -quiet u_dut/lopt]
    if {[llength $lp]} {
        set_switching_activity -static_probability 1.0 -toggle_rate 0.0 $lp
        pwr $tag lopt_kept_at_1 [get_property NAME $lp]
    }
    report_power -hierarchical_depth 3 -file $dir/power_zero.rpt
    pwr $tag reports_done zeroed_nets [llength $nets]
}

proc open_dcp {dcp} {
    open_checkpoint $dcp
    set c [get_cells -quiet u_dut]
    if {[llength $c] != 1} { pwr STOP no_u_dut_cell; exit 2 }
    pwr design [get_property TOP [current_design]] dut_ref [get_property REF_NAME $c] part [get_property PART [current_design]]
    units_mw
}

if {$mode eq "A"} {
    set netlist [lindex $argv 4]
    open_dcp $dcp
    set exp [expected_pins $kind]
    set seen [dict create]
    set fh [open $outdir/pins.tsv w]
    puts $fh "pin\tbase\tindex\tnets\tstatic_probability\ttoggle_rate_pct\tclass"
    set set_nets {}
    foreach p [lsort [get_pins -of_objects [get_cells u_dut] -filter {DIRECTION == IN}]] {
        set pn [get_property REF_PIN_NAME $p]
        if {![regexp {^([A-Za-z_0-9]+)(\[([0-9]+)\])?$} $pn -> base -- idx]} { pwr STOP unparsed_pin $pn; exit 2 }
        if {$idx eq ""} { set idx 0 }
        dict incr seen $base
        set r [rule $kind $base $idx]
        set nets [get_nets -quiet -of_objects $p]
        if {$r eq ""} { close $fh; pwr STOP unknown_pin $pn; exit 2 }
        if {$r eq "clock"} {
            puts $fh "$pn\t$base\t$idx\t[join $nets ,]\t-\t-\tclock(not set)"
            continue
        }
        if {[llength $nets] == 0} { puts $fh "$pn\t$base\t$idx\t-\t-\t-\tno_net"; pwr pin_no_net $pn; continue }
        lassign $r sp tr cls
        set_switching_activity -static_probability $sp -toggle_rate $tr $nets
        lappend set_nets {*}$nets
        puts $fh "$pn\t$base\t$idx\t[join $nets ,]\t$sp\t$tr\t$cls"
    }
    close $fh
    foreach b [dict keys $exp] {
        set n [expr {[dict exists $seen $b] ? [dict get $seen $b] : 0}]
        if {$n != [dict get $exp $b]} { pwr STOP pin_count $b $n expected [dict get $exp $b]; exit 2 }
    }
    foreach b [dict keys $seen] {
        if {![dict exists $exp $b]} { pwr STOP unexpected_pin_base $b; exit 2 }
    }
    set summ {}
    foreach b [lsort [dict keys $seen]] { lappend summ "$b=[dict get $seen $b]" }
    pwr A pins_ok [join $summ { }]
    if {[catch {report_switching_activity -file $outdir/pins_activity.rpt [lsort -unique $set_nets]} e]} {
        pwr A report_switching_activity_failed [string map {"\n" " "} $e]
    }
    reports A $outdir
    write_verilog -force -mode funcsim -cell u_dut $netlist
    pwr A netlist $netlist module [get_property REF_NAME [get_cells u_dut]]
    close_design
    pwr A done ok
} elseif {$mode eq "B"} {
    set n 0
    foreach saif [lrange $argv 4 5] {
        incr n
        set dir $outdir/S$n
        file mkdir $dir
        open_dcp $dcp
        set segs [dut_nets]
        set flat {}
        if {[catch {set flat [lsort -unique [get_property NAME [get_nets -quiet -top_net_of_hierarchical_group $segs]]]} e]} {
            pwr B$n top_net_count_failed [string map {"\n" " "} $e]
        }
        pwr B$n dut_signal_net_segments [llength $segs] dut_flat_nets [llength $flat]
        if {[catch {read_saif -strip_path tb -out_file $dir/saif_unmatched.txt $saif} e]} {
            pwr B$n read_saif_out_file_unsupported [string map {"\n" " "} $e]
            read_saif -strip_path tb $saif
        }
        pwr B$n read_saif $saif
        reports B$n $dir
        close_design
    }
    pwr B done ok
} else {
    pwr STOP bad_mode $mode
    exit 2
}

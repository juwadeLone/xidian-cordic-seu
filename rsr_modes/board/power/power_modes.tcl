# modes_board Stage 4B/F1: power.tcl of xidian-cordic-seu-export/scripts/campaigns/20261202-u12-power
# (itself from 20261201-lab-power-v4tc2 run2, D186/D187) adapted to the three multi-mode builds of ANY
# mode (CR/CV/LR/LV/HR/HV; the mode only changes the u_dut netlist, the pin rules are mode-independent).
# Read-only on the routed full-board checkpoints (nothing is written back to any .dcp).
#
#   vivado -mode batch -source power_modes.tcl -tclargs A <kind> <dcp> <outdir> <netlist.v>
#   vivado -mode batch -source power_modes.tcl -tclargs B <kind> <dcp> <outdir> <saif_S1> <saif_S2>
#
# kind: unp | tmr | rsr  (cseu_unp_modes_top / cseu_tmr_modes_top / cseu_rsr_modes_top,
# cordic_unprot_modes / cordic_tmr_modes / cordic_rsr_modes).  Pin inventory
# verified read-only on the routed DCPs (runs/HV/power_saif/pinq/):
#   unp: clk rst ce i_valid i_x[11:0] i_y[11:0] i_z[11:0]           (no lopt)
#   tmr: same + lopt                                              (opt_design reset alias)
#   rsr: same + lopt + i_rsr_en i_dwell[7:0] i_clear i_force_mask[12:0] i_force_load
# Every line meant for the runner starts with "PWR ".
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
# Pins added by opt_design (pin inventory runs/HV/power_saif/pinq/*.log):
#   tmr, rsr: lopt = the harness reset net alias (por reset, == ~rst as in the unp/rsr case of pin query
#             20261201-lab-power-pinq run2); rst is constant 0 here -> lopt constant 1.
proc rule {kind base idx} {
    if {$base eq "lopt"} { return {1.0 0.0 const1_not_rst} }
    if {$base eq "clk_repN_alias"} { return clock }
    switch -- $base {
        clk     { return clock }
        rst     { return {0.0 0.0 const0} }
        ce      { return {1.0 0.0 const1} }
        i_valid { return {1.0 0.0 const1} }
        i_x     { return {0.5 50.0 data} }
        i_y     { return {0.5 50.0 data} }
        i_z     { return {0.5 50.0 data} }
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
# expected number of u_dut input pins per base name (opt_design lopt/clk_repN_alias are optional 0..1)
proc expected_pins {kind} {
    set e [dict create clk 1 rst 1 ce 1 i_valid 1 i_x 12 i_y 12 i_z 12]
    if {$kind eq "rsr"} {
        dict set e i_rsr_en 1; dict set e i_clear 1; dict set e i_force_load 1
        dict set e i_force_mask 13; dict set e i_dwell 8
    }
    return $e
}
proc optional_pins {kind} {
    return [dict create lopt 1 clk_repN_alias 1]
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
    set optp [optional_pins $kind]
    foreach b [dict keys $exp] {
        set n [expr {[dict exists $seen $b] ? [dict get $seen $b] : 0}]
        if {$n != [dict get $exp $b]} { pwr STOP pin_count $b $n expected [dict get $exp $b]; exit 2 }
    }
    foreach b [dict keys $seen] {
        if {[dict exists $exp $b]} continue
        if {[dict exists $optp $b]} {
            set n [dict get $seen $b]
            if {$n > [dict get $optp $b]} { pwr STOP pin_count $b $n expected_max [dict get $optp $b]; exit 2 }
            continue
        }
        pwr STOP unexpected_pin_base $b; exit 2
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

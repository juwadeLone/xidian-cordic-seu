# Supplemental routed checks for the Tc2 rounding-ownership rebuild.
#   vivado -mode batch -nojournal -log <out>/log -source vivado/tc2_rounding_check.tcl \
#          -tclargs <routed.dcp> <out>
# Last line: TC2_ROUND_CHECK ... done ok|FAIL
lassign $argv dcp out
file mkdir $out
set fh [open [file join $out tc2_rounding_check.txt] w]
proc say {args} {
    global fh
    set line "TC2_ROUND_CHECK [join $args { }]"
    puts $line
    puts $fh $line
    flush stdout
    flush $fh
}
proc driver_cells_of_net {n} {
    set out {}
    foreach p [get_pins -quiet -leaf -of_objects $n -filter {DIRECTION == OUT}] {
        set c [get_cells -quiet -of_objects $p]
        if {$c ne ""} { lappend out [get_property NAME $c] }
    }
    return [lsort -unique $out]
}
if {[catch {
    open_checkpoint $dcp
    say input $dcp

    # 1. pb_tmr_vot content: terminal voter hierarchy, output registers, and constant cells
    # are enumerated; any other primitive is a violation.  Constants are reported separately.
    set bad {}; set consts 0; set voter_cells 0; set outregs 0
    foreach c [lsort [get_cells -quiet -of_objects [get_pblocks pb_tmr_vot]]] {
        set r [get_property REF_NAME $c]
        if {$r eq "GND" || $r eq "VCC"} { incr consts; continue }
        if {$c eq "u_dut/u_tmr/u_vot_out" || [string match "u_dut/u_tmr/u_vot_out/*" $c]} {
            incr voter_cells; continue
        }
        if {[regexp {^u_dut/u_tmr/(sin_q_reg(\[\d+\])?|valid_q_reg)$} $c]} {
            incr outregs; continue
        }
        lappend bad "$c|$r"
    }
    say pb_tmr_vot voter_hier_cells $voter_cells output_regs $outregs const_cells $consts unexpected [llength $bad]
    foreach x $bad { say pb_tmr_vot_unexpected $x }

    # 2. one u_round per domain, nonzero and equal primitive-cell counts
    set counts {}
    set ok_round 1
    foreach d {0 1 2} {
        set inst [get_cells -quiet "u_dut/u_tmr/gen_dom\[$d\].u_round"]
        if {$inst eq ""} {
            say round_instance domain $d missing
            set ok_round 0
            lappend counts -1
        } else {
            set cs [get_cells -hierarchical -quiet -filter "IS_PRIMITIVE && NAME =~ u_dut/u_tmr/gen_dom\[$d\].u_round/*"]
            say round_instance domain $d cells [llength $cs]
            if {[llength $cs] == 0} { set ok_round 0 }
            lappend counts [llength $cs]
        }
    }
    if {[lindex $counts 0] != [lindex $counts 1] || [lindex $counts 1] != [lindex $counts 2]} { set ok_round 0 }
    say round_counts_equal [expr {$ok_round ? "yes" : "NO"}]

    # 3. no driver cell may drive input pins belonging to two different u_vot_out input ports
    set uv [get_cells -quiet u_dut/u_tmr/u_vot_out]
    if {$uv eq ""} { error "u_vot_out not found" }
    set portdrv [dict create]
    foreach p [get_pins -quiet -of_objects $uv -filter {DIRECTION == IN}] {
        set pn [get_property NAME $p]
        if {![regexp {(a|b|c)\[(\d+)\]$} $pn -> port bit]} continue
        set n [get_nets -quiet -of_objects $p]
        if {$n eq ""} continue
        foreach dc [driver_cells_of_net $n] {
            if {![dict exists $portdrv $dc]} { dict set portdrv $dc [dict create] }
            set inner [dict get $portdrv $dc]
            dict set inner $port 1
            dict set portdrv $dc $inner
        }
    }
    set shared {}
    dict for {dc ports} $portdrv {
        if {[dict size $ports] > 1} { lappend shared "$dc|[join [lsort [dict keys $ports]] +]" }
    }
    say uvotout_input_driver_cells [dict size $portdrv] shared_across_ports [llength $shared]
    foreach x $shared { say uvotout_shared_driver $x }

    set ok [expr {[llength $bad] == 0 && $ok_round && [llength $shared] == 0}]
    say done [expr {$ok ? "ok" : "FAIL"}]
    close $fh
    if {!$ok} { exit 1 }
} err]} {
    say done FAIL [string map {"\n" " | "} $err]
    close $fh
    exit 1
}

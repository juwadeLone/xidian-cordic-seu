# Read-only per-bit voter input driver query for the modes-board TMR-HV-D build
# (Stage 4A).  Adapted from rsr_modes/tmr/ooc/xdomain_query.tcl (itself from
# TMR_review TRIM_review_B.md sec.6.1).  open_checkpoint only; no writeback,
# no opt/place/route.
#
# modes_board kernel: 39 per-domain boundary voters
#   u_dut/gen_dom[d].(g_v0*|gen_votm[j].g_v*|g_v12*).u_vot   (a<-dom0 b<-dom1 c<-dom2)
# plus the shared terminal voter u_dut/u_vot_out
#   (.a=cand[0] .b=cand[1] .c=cand[2], driven by the per-domain u_round cones).
# The trim_pack/trim_exp/R0C-expand functions are compile-time bit permutations,
# so each voter input bit is driven directly by a gen_dom[d] boundary register
# (or a constant) -- dom_of() on the driver cell gives the data domain.
#
#   vivado -mode batch -nojournal -log <out>/xdomain.log \
#          -source vivado/xdomain_modes.tcl -tclargs <tmrd_routed.dcp> <out.tsv>
#
# Writes the TSV and prints "XDOMAIN <n>" / "XDOMAIN_DONE".  Expect XDOMAIN 0.
lassign $argv dcp outtsv
open_checkpoint $dcp
set fp [open $outtsv w]
puts $fp "voter\tport\tbit\tdrv_cell\tref_name\tinit\tdomain\tverdict"

proc dom_of {cellname} {
    if {[regexp {gen_dom\[(\d)\]} $cellname -> d]} { return "dom$d" }
    return "non-dom"
}

proc leaf_driver {pin} {
    set net [get_nets -quiet -of_objects $pin]
    if {$net eq ""} { return [list NONE - - -] }
    set drv [get_pins -quiet -leaf -of_objects $net -filter {DIRECTION == OUT}]
    if {[llength $drv] == 0} { return [list NONE - - -] }
    set dp [lindex $drv 0]
    set cell [get_cells -quiet -of_objects $dp]
    if {$cell eq ""} { return [list NONE - - -] }
    set ref [get_property REF_NAME $cell]
    set init "-"
    if {[string match FD* $ref] || $ref eq "LUT1" || $ref eq "LUT2" || $ref eq "LUT3" || $ref eq "LUT4" || $ref eq "LUT5" || $ref eq "LUT6"} {
        set init [get_property INIT $cell]
    }
    return [list $cell $ref $init [dom_of $cell]]
}

# voter instances: 39 boundary voters (named u_vot) + 1 terminal (u_vot_out)
set bvoters [get_cells -quiet -hierarchical *u_vot]
set tvoters [get_cells -quiet -hierarchical *u_vot_out]
set voters [concat $bvoters $tvoters]
puts "VOTER_COUNT [llength $voters] (boundary [llength $bvoters] + terminal [llength $tvoters])"
set nx 0; set nok 0; set nconst 0; set nnone 0
foreach v $voters {
    set tag $v
    if {[regexp {gen_dom\[(\d)\]} $v -> dd]} { set vdom "dom$dd" } else { set vdom "top" }
    foreach port {a b c} {
        for {set k 0} {$k < 64} {incr k} {
            set pin [get_pins -quiet "$v/$port\[$k\]"]
            if {$pin eq ""} { break }
            set r [leaf_driver $pin]
            lassign $r cell ref init dom
            set pdom [expr {$port eq "a" ? 0 : ($port eq "b" ? 1 : 2)}]
            if {$cell eq "NONE"} {
                set vd none; incr nnone
            } elseif {$ref eq "GND" || $ref eq "VCC"} {
                set vd const; incr nconst
            } elseif {$dom eq "dom$pdom"} {
                set vd ok; incr nok
            } else {
                set vd XDOMAIN; incr nx
                puts "XDOMAIN_PIN $vdom:$v $port\[$k\] drv=$cell ref=$ref dom=$dom want=dom$pdom"
            }
            puts $fp "$vdom:$v\t$port\t$k\t$cell\t$ref\t$init\t$dom\t$vd"
        }
    }
}
puts "XDOMAIN_SUMMARY ok=$nok const=$nconst xdomain=$nx none=$nnone"
puts "XDOMAIN $nx"
puts "XDOMAIN_DONE"
close $fp
close_design

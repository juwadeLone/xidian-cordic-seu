# Read-only per-bit voter input driver query (review TRIM_review_B.md sec.6.1).
# open_checkpoint only; no writeback, no opt/place/route.
# argv: <routed.dcp path> <out.tsv path>
lassign $argv dcp outtsv
open_checkpoint $dcp
set fp [open $outtsv w]
puts $fp "voter\tport\tbit\tdrv_cell\tref_name\tinit\tdomain\tverdict"

proc dom_of {cellname} {
    if {[regexp {gen_dom\[(\d)\]} $cellname -> d]} { return "dom$d" }
    return "non-dom"
}

proc leaf_driver {pin} {
    # returns list: drv_cell ref_name init domain
    set net [get_nets -quiet -of_objects $pin]
    if {$net eq ""} { return [list NONE - - -] }
    set drv [get_pins -quiet -leaf -of_objects $net -filter {DIRECTION == OUT}]
    if {[llength $drv] == 0} {
        # maybe driven by a portless constant net: check net for GND/VCC property
        set nt [get_property TYPE $net]
        return [list NONE - - -]
    }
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

# voter instances: 39 boundary voters + 1 terminal
set bvoters [get_cells -quiet -hierarchical *u_vot]
set tvoters [get_cells -quiet -hierarchical u_vot_out]
set voters [concat $bvoters $tvoters]
puts "VOTER_COUNT [llength $voters]"
foreach v $voters {
    # voter identity: extract gen_dom[d] + boundary tag from path
    set tag $v
    if {[regexp {gen_dom\[(\d)\]} $v -> dd]} { set vdom "dom$dd" } else { set vdom "top" }
    foreach port {a b c} {
        for {set k 0} {$k < 64} {incr k} {
            set pin [get_pins -quiet "$v/$port\[$k\]"]
            if {$pin eq ""} { break }
            set r [leaf_driver $pin]
            lassign $r cell ref init dom
            # verdict rule: a<-dom0 b<-dom1 c<-dom2, or GND/VCC constant
            set pdom [expr {$port eq "a" ? 0 : ($port eq "b" ? 1 : 2)}]
            if {$ref eq "GND" || $ref eq "VCC"} {
                set vd const
            } elseif {$dom eq "dom$pdom"} {
                set vd ok
            } else {
                set vd XDOMAIN
            }
            puts $fp "$vdom:$v\t$port\t$k\t$cell\t$ref\t$init\t$dom\t$vd"
        }
    }
}
puts "XQUERY_DONE"
close $fp

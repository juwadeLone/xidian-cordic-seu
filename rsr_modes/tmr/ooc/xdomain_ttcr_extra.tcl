# Read-only extra query for TT-CR (review TRIM_review_B.md sec.6.1).
# open_checkpoint only; no writeback, no opt/place/route.
# argv: <routed.dcp path>
lassign $argv dcp
open_checkpoint $dcp
foreach d {0 1 2} {
    set c [get_cells -quiet u_dut/gen_dom[$d].gen_st[0].u_st/q_x_reg[11]]
    if {$c eq ""} { puts "QX11_DOM$d ABSENT" } else {
        puts "QX11_DOM$d PRESENT ref=[get_property REF_NAME $c] init=[get_property INIT $c]"
    }
}
set c0 [get_cells -quiet u_dut/gen_dom[0].gen_st[0].u_st/q_x_reg[11]]
if {$c0 ne ""} {
    set dpin [get_pins -quiet $c0/D]
    set n [get_nets -quiet -of_objects $dpin]
    set drv [get_pins -quiet -leaf -of_objects $n -filter {DIRECTION == OUT}]
    if {[llength $drv] == 0} { puts "QX11_D none" } else {
        set dc [get_cells -quiet -of_objects [lindex $drv 0]]
        puts "QX11_D driver_cell=$dc ref=[get_property REF_NAME $dc] init=[get_property INIT $dc]"
    }
}
puts "EXTRA_DONE"

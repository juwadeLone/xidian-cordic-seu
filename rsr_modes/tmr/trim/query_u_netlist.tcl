# query_u_netlist.tcl — task 20261206-lab-rsr-modes-tmrtrim, A segment.
# Read-only netlist query of a P3 U-<mode> routed.dcp.
# Usage: vivado -mode batch -nojournal -log <log> -source query_u_netlist.tcl \
#        -tclargs <dcp> <seq_tsv_out> <pins_tsv_out>
# Writes:
#  seq TSV : name<TAB>REF_NAME<TAB>field<TAB>bit-or-'-'  (all seq cells under u_dut)
#  pin TSV : pin_name<TAB>net<TAB>drv_pin<TAB>drv_ref<TAB>drv_cell<TAB>n_leaf_loads
#            one line per consumer pin of every voted field bit (card 2.2/2.3).
# No writeback, no opt/place/route.

lassign $argv dcp seqout pinout
open_checkpoint $dcp

set fh [open $seqout w]
puts $fh "name\tref\tfield\tbit"
foreach c [get_cells -quiet -hier -filter {NAME =~ u_dut/* && IS_SEQUENTIAL}] {
    set nm  [get_property NAME $c]
    set ref [get_property REF_NAME $c]
    set fld -
    set bit -
    if {[regexp {/(q_x|q_y|q_z|q_neg|q_v|x0|y0|z0|neg0|v0)_reg(?:\[([0-9]+)\])?$} $nm m f b]} {
        set fld $f
        if {[info exists b] && $b ne ""} { set bit $b }
    }
    puts $fh "$nm\t$ref\t$fld\t$bit"
}
close $fh

# helper: escape generate brackets for exact match
proc gq {name} {
    set e [string map {[ \[ ] \]} $name]
    return [get_pins -quiet $e]
}

set pf [open $pinout w]
puts $pf "pin\tnet\tdrv_pin\tdrv_ref\tdrv_cell\tn_leaf_loads"
proc pinline {pf pin} {
    set p [gq $pin]
    if {$p eq ""} { puts $pf "$pin\tPIN_MISSING\t-\t-\t-\t-"; return }
    set net [get_nets -quiet -of_objects $p]
    if {$net eq ""} { puts $pf "$pin\tPIN_NO_NET\t-\t-\t-\t-"; return }
    set dn [get_property NAME $net]
    set drvpin [get_pins -quiet -leaf -of_objects $net -filter {DIRECTION == OUT}]
    set drvref - ; set drvcell -
    if {$drvpin ne ""} {
        set dc [get_cells -quiet -of_objects $drvpin]
        if {$dc ne ""} {
            set drvref [get_property REF_NAME $dc]
            set drvcell [get_property NAME $dc]
        }
    }
    set loads [get_pins -quiet -leaf -of_objects $net -filter {DIRECTION == IN}]
    set nl 0
    if {$loads ne ""} { set nl [llength $loads] }
    puts $pf "$pin\t$dn\t$drvpin\t$drvref\t$drvcell\t$nl"
}

# consumer pins, card 2.3 table:
#   boundary b in 1..11 -> u_dut/g_st[b].u_st/in0_{x,y,z}[k], in0_neg, in0_v
#   boundary 12        -> u_dut/u_out/{x,y,z}12[k], n12, v12
#   boundary 0         -> u_dut/g_st[0].u_st/in0_*
for {set j 0} {$j <= 11} {incr j} {
    set st "u_dut/g_st\[$j\].u_st"
    for {set k 0} {$k <= 18} {incr k} { pinline $pf "$st/in0_x\[$k\]"; pinline $pf "$st/in0_y\[$k\]" }
    for {set k 0} {$k <= 17} {incr k} { pinline $pf "$st/in0_z\[$k\]" }
    pinline $pf "$st/in0_neg"
    pinline $pf "$st/in0_v"
}
set st "u_dut/u_out"
for {set k 0} {$k <= 18} {incr k} { pinline $pf "$st/x12\[$k\]"; pinline $pf "$st/y12\[$k\]" }
for {set k 0} {$k <= 17} {incr k} { pinline $pf "$st/z12\[$k\]" }
pinline $pf "$st/n12"
pinline $pf "$st/v12"
close $pf

close_project
exit

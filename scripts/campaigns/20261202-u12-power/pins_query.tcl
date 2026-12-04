# Task 20261201-lab-power-pinq: read-only query of the u_dut boundary of one routed full-board checkpoint
# (follow-up of 20261201-lab-power-v4tc2, which stopped at the unknown u_dut input pin "lopt").
# Nothing is written to the .dcp; no optimisation, placement or routing command is run.
#
#   vivado -mode batch -source pins_query.tcl -tclargs <kind> <dcp> <outdir>
#
# Writes to <outdir>:
#   pins_all.tsv  every u_dut pin (both directions): name, direction, class (expected | other), the net on the
#                 harness side (-boundary_type upper) and on the u_dut side (lower), the flat (top) net, the
#                 net TYPE, the leaf drivers and the number of leaf loads inside / outside u_dut
#   cones.txt     first line "# other_pins <n>"; for every pin of class "other": the driver cone of its flat net, 4 levels deep (cell, REF_NAME,
#                 INIT for LUTs, each input pin and its flat net; "cut depth" / "cut lines" where it stops early);
#                 clock pins (C) of sequential cells are not followed
#   (pq_lines also get "PQ missing_expected <base>" for table names with no u_dut pin)
#   lopt_loads.txt first line "# other_pins <n>"; for every pin of class "other": up to 50 leaf loads (pin, REF_NAME) on each side
# Every line meant for the runner starts with "PQ ".
set kind [lindex $argv 0]
set dcp  [lindex $argv 1]
set out  [lindex $argv 2]
file mkdir $out

proc pq {args} { puts "PQ [join $args { }]" }

# expected u_dut port base names per kind (power card 87ab667a, tb_power.sv)
proc expected {kind} {
    set e [list clk rst ce i_valid i_phase o_valid o_sin]
    if {$kind eq "rsr"} {
        lappend e o_ready i_rsr_en i_dwell i_clear i_force_mask i_force_load \
                  o_mask o_pos o_cpos o_roving o_alarm o_alarm_why o_coll o_mis
    }
    return $e
}

proc nm {objs} {
    set r {}
    foreach o $objs { lappend r [get_property NAME $o] }
    if {[llength $r] == 0} { return "-" }
    return [join $r ,]
}

# Returns a Vivado collection, never a bare element: [lindex] of a collection gives one object, and a later
# foreach over that single object re-parses it as a list and hands get_property a plain name string
# ("Invalid option value ... specified for 'object'", the failure of the first run, lab 695436444).
proc topnet {n} {
    if {[llength $n] == 0} { return {} }
    set t {}
    if {[catch {set t [get_nets -quiet -top_net_of_hierarchical_group $n]}] || [llength $t] == 0} { return $n }
    return $t
}

set ::lines 0
proc cone {fh pre net depth} {
    if {$depth <= 0} { puts $fh "${pre}cut depth"; return }
    if {$::lines > 3000} { puts $fh "${pre}cut lines"; return }
    set t [topnet $net]
    set ty [get_property -quiet TYPE $t]
    set prt [get_ports -quiet -of_objects $t]
    if {[llength $prt]} { puts $fh "${pre}port [nm $prt]"; incr ::lines }
    if {$ty eq "GROUND" || $ty eq "POWER"} { puts $fh "${pre}const $ty"; incr ::lines; return }
    foreach d [get_pins -quiet -leaf -of_objects $t -filter {DIRECTION == OUT}] {
        set c [get_cells -of_objects $d]
        set ref [get_property REF_NAME $c]
        set init [get_property -quiet INIT $c]
        if {$init eq ""} { set init "-" }
        puts $fh "${pre}driver [get_property NAME $d] ref $ref init $init"
        incr ::lines
        foreach ip [lsort [get_pins -quiet -of_objects $c -filter {DIRECTION == IN}]] {
            set pn [get_property REF_PIN_NAME $ip]
            set inet [get_nets -quiet -of_objects $ip]
            if {[llength $inet] == 0} { puts $fh "${pre}  in $pn -"; incr ::lines; continue }
            set it [topnet $inet]
            puts $fh "${pre}  in $pn [get_property NAME $it] type [get_property -quiet TYPE $it]"
            incr ::lines
            if {[get_property -quiet IS_SEQUENTIAL $c] && ($pn eq "C" || $pn eq "CLK")} { continue }
            cone $fh "${pre}    " $inet [expr {$depth - 1}]
        }
    }
}

open_checkpoint $dcp
set cell [get_cells -quiet u_dut]
if {[llength $cell] != 1} { pq STOP no_u_dut_cell; exit 2 }
pq design [get_property TOP [current_design]] dut_ref [get_property REF_NAME $cell]
set exp [expected $kind]

set fh [open $out/pins_all.tsv w]
puts $fh "pin\tdir\tclass\tnet_upper\tnet_lower\tflat_net\tnet_type\tleaf_drivers\tloads_in_dut\tloads_outside"
set other {}
set nin 0; set nout 0; set ::pin_errors 0
foreach p [lsort [get_pins -of_objects $cell]] {
  if {[catch {
    set pn  [get_property REF_PIN_NAME $p]
    set dir [get_property DIRECTION $p]
    if {$dir eq "IN"} { incr nin } else { incr nout }
    regexp {^([A-Za-z_0-9]+)} $pn -> base
    set cls [expr {[lsearch -exact $exp $base] >= 0 ? "expected" : "other"}]
    set ::seen_base($base) 1
    set up {}; set lo {}
    catch {set up [get_nets -quiet -of_objects $p -boundary_type upper]}
    catch {set lo [get_nets -quiet -of_objects $p -boundary_type lower]}
    set any $up
    if {[llength $any] == 0} { set any $lo }
    if {[llength $any] == 0} { set any [get_nets -quiet -of_objects $p] }
    if {[llength $any] == 0} { pq pin_no_net $pn }
    set t [topnet $any]
    set ty "-"; set drv "-"; set lin 0; set lout 0
    if {[llength $t]} {
        set ty  [get_property -quiet TYPE $t]
        set drv [nm [get_pins -quiet -leaf -of_objects $t -filter {DIRECTION == OUT}]]
        foreach l [get_pins -quiet -leaf -of_objects $t -filter {DIRECTION == IN}] {
            if {[string match "u_dut/*" [get_property NAME $l]]} { incr lin } else { incr lout }
        }
    }
    puts $fh "$pn\t$dir\t$cls\t[nm $up]\t[nm $lo]\t[nm $t]\t$ty\t$drv\t$lin\t$lout"
    if {$cls eq "other"} { lappend other [list $p $pn $dir $t] }
  } err]} { incr ::pin_errors; pq pin_error [get_property NAME $p] [string map {"\n" " "} $err] }
}
close $fh
pq pins in $nin out $nout other [llength $other] pin_errors $::pin_errors
foreach o $other { pq other_pin [lindex $o 1] dir [lindex $o 2] }
# expected base names with no u_dut pin at all (e.g. a port optimised away); recorded, not a stop
foreach b $exp { if {![info exists ::seen_base($b)]} { pq missing_expected $b } }

set fc [open $out/cones.txt w]
set fl [open $out/lopt_loads.txt w]
puts $fc "# other_pins [llength $other]"
puts $fl "# other_pins [llength $other]"
foreach o $other {
    lassign $o p pn dir t
    puts $fc "== $pn ($dir) flat net [nm $t]"
    set ::lines 0
    if {[llength $t] && [catch {cone $fc "  " $t 4} err]} { pq cone_error $pn [string map {"\n" " "} $err]; puts $fc "  cone_error [string map {"\n" " "} $err]" }
    puts $fl "== $pn ($dir) flat net [nm $t]"
    if {[llength $t]} {
        set ins {}; set outs {}
        foreach l [get_pins -quiet -leaf -of_objects $t -filter {DIRECTION == IN}] {
            set s "[get_property NAME $l] [get_property REF_NAME [get_cells -of_objects $l]]"
            if {[string match "u_dut/*" [get_property NAME $l]]} { lappend ins $s } else { lappend outs $s }
        }
        puts $fl "  loads_in_dut [llength $ins]"
        foreach s [lrange [lsort $ins] 0 49] { puts $fl "    $s" }
        puts $fl "  loads_outside [llength $outs]"
        foreach s [lrange [lsort $outs] 0 49] { puts $fl "    $s" }
    }
}
close $fc
close $fl
close_design
if {$::pin_errors} { pq STOP pin_errors $::pin_errors; exit 2 }
pq done ok

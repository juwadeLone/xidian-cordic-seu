# Post-route region check of the CORDIC SEU build (plan V2 stage 1 item 5; frozen spec D008 §5 item 6).
# Sourced by build_cseu.tcl on the routed design, or by region_check_dcp.tcl on a routed checkpoint;
# writes <out>/region_check.txt and prints "REGION_CHECK <name> <value>" lines.
#
# A frame column is (clock-region row, CLB/INT tile column): every CLB and INT tile of one column inside
# one clock-region row is configured by the same frames.  Vivado 2018.3 tiles have no CLOCK_REGION
# property (task 20261109-lab-build1), so the key comes from the tile name: in the CLB/INT grid of the
# XC7K325T a CLB tile and its INT tile share the X index (CLBLM_L_X40 | INT_L_X40), and clock-region
# row r spans name indices Y = 50r .. 50r+49 (get_clock_regions: X0Y1 = INT_R_X49Y50 .. LIOB33_SING_X0Y99).
# Tiles outside the CLB/INT grid (HCLK, BRAM, DSP, IOB, clocking) are counted separately.
# Checked:
#   dut_columns          frame columns holding DUT cells
#   shared_cell_columns  of those, columns that also hold a non-DUT cell                     -> must be 0
#   dut_srl / dut_lutram / dut_dsp / dut_bram                                                 -> must be 0
#   dut_iter_hier        cordic_sin_iter instances under u_dut                                -> 13
#   foreign_pips_in_dut_columns  PIPs of nets with no DUT pin, in CLB/INT tiles of DUT columns -> must be 0
#   iface_pips_in_dut_columns    PIPs of nets that have DUT and non-DUT pins (the interface), counted only
#   dut_pips_outside_grid        PIPs of DUT-only nets in tiles outside the CLB/INT grid, counted only
# The three PIP counts above are summed over every hierarchical segment get_nets returns, so a physical
# net with several hierarchical names is counted several times (D013, D015); they are kept unchanged for
# comparison with earlier builds.  Counted once per distinct PIP (D016):
#   foreign_pips_unique / foreign_nets   distinct foreign PIPs and the physical nets owning them -> 0
#   iface_pips_unique / iface_nets       distinct interface PIPs and nets (per net: region_iface_nets.txt)
#   iface_pips_clock                     of those, PIPs of GLOBAL_CLOCK nets
# A physical net is named by its PARENT property; "foreign_pip" detail lines are written once per PIP,
# and per net in region_foreign_nets.txt.
proc rc_say {fh k v} { puts "REGION_CHECK $k $v"; puts $fh "$k\t$v" }

# tile name -> "row:X" frame-column key, or "" for a tile outside the CLB/INT grid
proc rc_key {tile} {
    if {![regexp {^(CLBL[LM]_[LR]|INT_[LR])_X(\d+)Y(\d+)$} $tile -> type x y]} { return "" }
    return "[expr {$y / 50}]:$x"
}

proc region_check {out} {
    set fh [open [file join $out region_check.txt] w]
    set dut_cells [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/*}]
    set oth_cells [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME !~ u_dut/* && PRIMITIVE_LEVEL != MACRO}]
    rc_say $fh dut_primitives [llength $dut_cells]
    set dcols [dict create]
    set dut_off_grid 0
    foreach c $dut_cells {
        set s [get_sites -quiet -of_objects $c]
        if {$s eq ""} continue
        set k [rc_key [get_tiles -of_objects $s]]
        if {$k eq ""} { incr dut_off_grid; puts $fh "dut_cell_off_grid\t$c\t$s"; continue }
        dict set dcols $k 1
    }
    rc_say $fh dut_columns [dict size $dcols]
    rc_say $fh dut_column_list [lsort -dictionary [dict keys $dcols]]
    rc_say $fh dut_cells_off_grid $dut_off_grid
    set shared [dict create]
    foreach c $oth_cells {
        set s [get_sites -quiet -of_objects $c]
        if {$s eq ""} continue
        set k [rc_key [get_tiles -of_objects $s]]
        if {$k ne "" && [dict exists $dcols $k]} { dict set shared $k 1; puts $fh "shared_cell\t$k\t$c\t$s" }
    }
    rc_say $fh shared_cell_columns [dict size $shared]
    rc_say $fh dut_srl    [llength [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/* && REF_NAME =~ SRL*}]]
    rc_say $fh dut_lutram [llength [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/* && (REF_NAME =~ RAM* || PRIMITIVE_GROUP == DMEM)}]]
    rc_say $fh dut_dsp    [llength [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/* && REF_NAME =~ DSP*}]]
    rc_say $fh dut_bram   [llength [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/* && PRIMITIVE_GROUP == BLOCKRAM}]]
    rc_say $fh dut_iter_hier [llength [get_cells -hierarchical -quiet -filter {NAME =~ u_dut/* && REF_NAME =~ cordic_sin_iter*}]]
    set foreign 0; set iface 0; set dut_off 0
    set fpip [dict create]; set ipip [dict create]; set fnet [dict create]; set inet [dict create]
    set iclk 0
    foreach n [get_nets -hierarchical -quiet -filter {TYPE != POWER && TYPE != GROUND && ROUTE_STATUS == ROUTED}] {
        set nd 0; set no 0
        foreach p [get_pins -quiet -leaf -of_objects $n] { if {[string match u_dut/* $p]} { incr nd } else { incr no } }
        set par [get_property -quiet PARENT $n]
        if {$par eq ""} { set par $n }
        set isclk [expr {[get_property -quiet TYPE $n] eq "GLOBAL_CLOCK"}]
        foreach p [get_pips -quiet -of_objects $n] {
            set k [rc_key [lindex [split $p /] 0]]
            if {$k eq ""} { if {$nd > 0 && $no == 0} { incr dut_off }; continue }
            if {![dict exists $dcols $k]} continue
            if {$nd > 0 && $no == 0} continue
            if {$nd > 0} {
                incr iface
                if {![dict exists $ipip $p]} {
                    dict set ipip $p 1; dict incr inet $par
                    if {$isclk} { incr iclk }
                }
            } else {
                incr foreign
                if {![dict exists $fpip $p]} { dict set fpip $p 1; dict incr fnet $par; puts $fh "foreign_pip\t$par\t$p" }
            }
        }
    }
    rc_say $fh foreign_pips_in_dut_columns $foreign
    rc_say $fh iface_pips_in_dut_columns $iface
    rc_say $fh dut_pips_outside_grid $dut_off
    rc_say $fh foreign_pips_unique [dict size $fpip]
    rc_say $fh foreign_nets [dict size $fnet]
    rc_say $fh iface_pips_unique [dict size $ipip]
    rc_say $fh iface_nets [dict size $inet]
    rc_say $fh iface_pips_clock $iclk
    close $fh
    foreach {name d} [list region_foreign_nets.txt $fnet region_iface_nets.txt $inet] {
        set g [open [file join $out $name] w]
        foreach {net cnt} [dict get $d] { puts $g "$cnt\t$net" }
        close $g
    }
}

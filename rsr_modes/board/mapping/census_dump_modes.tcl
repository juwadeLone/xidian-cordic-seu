# Census dump -- modes_board copy of V32 census_dump.tcl (plan V2 stage 2, D019).
# Only change: NET-row driver/load cell lists fall back to pin names when an endpoint
# sits on a top-level port pin (empty get_cells list made get_property NAME fail on
# the RSR-HV checkpoint).  Row formats unchanged.
#
#   vivado -mode batch -nojournal -source mapping/census_dump.tcl -tclargs <routed.dcp> <out_dir> [<clock regions>]
#
# Port of reference/ftd_wp6/results/wp6/bit_attribution_dump.tcl and lut_pins_dump.tcl (WP6-A; their
# G1 / G2 self-checks passed on xc7k325t with Vivado 2018.3).  The row formats are those of the
# originals, so mapping/census.py parses them with the WP6-A rules.  Changes:
#   * the region is an argument (default X0Y1, the DUT clock region, D009) instead of the FFT regions;
#   * one pass writes LUT rows (bit_attribution_dump) and LUTPIN rows (lut_pins_dump), the latter
#     only for LUTs in region tiles; no sharding (the design has ~10k nets, not 90k);
#   * the DUT frame columns are recomputed with the rule of vivado/region_check.tcl and written to
#     the meta file, so the census can check that it reads the checkpoint the region check passed;
#   * (D120) LUT6_2 macros are written as their two leaves <macro>/LUT6 and <macro>/LUT5.
# The checkpoint is never saved; nothing is placed, routed or modified.
#
# Files in <out_dir> (tab separated):
#   census_dump.sites.tsv    SITES  <tile> <site> ...                 CLB tiles of the region
#   census_dump.cells.tsv    CELL   <cell> <ref> <site> <bel> <tile>   placed leaf cells in region tiles
#   census_dump.luts.tsv     LUT    <cell> <INIT> <pin>=<bel_pin>;...  LUT cells of cells.tsv
#   census_dump.lutpins.tsv  LUTPIN <cell> <pin>=<bel_pin>@<net>;...   same LUT cells
#   census_dump.pips.tsv     NET    <net> <TYPE> {<driver cells>} {<load cells>}
#                            PIP    <net> <pip>                       every parent net with a pip in a
#                                                                     region tile; only those pips
#   census_dump.meta.tsv     <key>  <value>
# Console lines "CENSUS_DUMP <key> <value>"; the last one is "CENSUS_DUMP done ok" or
# "CENSUS_DUMP done FAIL <message>".  Vivado 2018.3 runs Tcl 8.5: no lmap, no lsort -stride.

proc cd_say {args} { puts "CENSUS_DUMP [join $args { }]"; flush stdout }

proc rc_key {tile} {
    # same rule as vivado/region_check.tcl
    if {![regexp {^(CLBL[LM]_[LR]|INT_[LR])_X(\d+)Y(\d+)$} $tile -> type x y]} { return "" }
    return "[expr {$y / 50}]:$x"
}

proc census_dump {dcp outdir regions} {
    file mkdir $outdir
    open_checkpoint $dcp
    set pfx [file join $outdir census_dump]
    foreach k {sites cells luts lutpins pips meta} { set fh($k) [open $pfx.$k.tsv w] }
    set meta {}
    lappend meta [list vivado_version [version -short]] [list dcp [file normalize $dcp]] [list regions $regions]

    # region tiles
    set rtiles [dict create]
    foreach r $regions {
        foreach t [get_tiles -of_objects [get_clock_regions $r]] { dict set rtiles [get_property NAME $t] 1 }
    }
    cd_say region_tiles [dict size $rtiles]
    lappend meta [list region_tiles [dict size $rtiles]]

    # 1. CLB tiles and their sites
    set n 0
    foreach tn [lsort [dict keys $rtiles]] {
        if {![regexp {^CLBL[LM]_[LR]_X} $tn]} continue
        set sites [get_sites -quiet -of_objects [get_tiles $tn]]
        if {[llength $sites]} {
            puts $fh(sites) "SITES\t$tn\t[join [get_property NAME $sites] \t]"
            incr n
        }
    }
    cd_say sites_tiles $n
    lappend meta [list clb_tiles $n]

    # 2. placed leaf cells in region tiles; LUT INIT and pin maps
    set leaf [get_cells -hier -quiet -filter {IS_PRIMITIVE && PRIMITIVE_LEVEL != INTERNAL && LOC != ""}]
    # D120: a LUT6_2 macro has no pin map of its own (its pins carry no BEL pins).  Replace each one
    # by its two INTERNAL leaves <macro>/LUT6 (6LUT) and <macro>/LUT5 (5LUT), which carry the INIT
    # and the pin map of each half.  Designs without LUT6_2 give the same rows as before.
    set m62 [dict create]; set keep {}
    foreach c $leaf {
        if {[get_property REF_NAME $c] eq "LUT6_2"} {
            dict set m62 [get_property NAME $c] 0
        } else {
            lappend keep $c
        }
    }
    set n62leaf 0
    if {[dict size $m62]} {
        foreach c [get_cells -hier -quiet -filter {PRIMITIVE_LEVEL == INTERNAL && LOC != ""}] {
            set cn [get_property NAME $c]
            set par [string range $cn 0 [expr {[string last / $cn] - 1}]]
            if {![dict exists $m62 $par]} continue
            if {[lsearch -exact {LUT6 LUT5} [get_property REF_NAME $c]] < 0} {
                error "LUT6_2 leaf $cn has REF_NAME [get_property REF_NAME $c]"
            }
            lappend keep $c; dict incr m62 $par; incr n62leaf
        }
        set nbad 0
        dict for {k v} $m62 { if {$v != 2} { incr nbad } }
        if {$nbad} { error "$nbad LUT6_2 macros without exactly two placed leaves" }
    }
    set leaf $keep
    cd_say lut6_2_macros [dict size $m62] leaves $n62leaf
    lappend meta [list lut6_2_macros [dict size $m62]] [list lut6_2_leaves $n62leaf]
    set site_tile [dict create]
    set kept 0; set nlut 0
    foreach c $leaf {
        set loc [get_property LOC $c]
        if {![dict exists $site_tile $loc]} {
            set s [get_sites -quiet $loc]
            set t [expr {[llength $s] ? [get_property NAME [get_tiles -quiet -of_objects $s]] : ""}]
            dict set site_tile $loc $t
        }
        set tile [dict get $site_tile $loc]
        if {$tile eq "" || ![dict exists $rtiles $tile]} continue
        set ref [get_property REF_NAME $c]
        set name [get_property NAME $c]
        puts $fh(cells) "CELL\t$name\t$ref\t$loc\t[get_property BEL $c]\t$tile"
        incr kept
        if {[string match LUT* $ref]} {
            set pm {}; set pn {}
            foreach p [get_pins -quiet -of_objects $c -filter {DIRECTION == IN}] {
                set bp [get_bel_pins -quiet -of_objects $p]
                set nt [get_nets -quiet -of_objects $p]
                set nn [expr {[llength $nt] ? [get_property NAME [lindex $nt 0]] : ""}]
                lappend pm "[get_property REF_PIN_NAME $p]=[join $bp ,]"
                lappend pn "[get_property REF_PIN_NAME $p]=[join $bp ,]@$nn"
            }
            puts $fh(luts) "LUT\t$name\t[get_property INIT $c]\t[join $pm \;]"
            puts $fh(lutpins) "LUTPIN\t$name\t[join $pn \;]"
            incr nlut
        }
    }
    cd_say cells_leaf_total [llength $leaf] kept $kept luts $nlut
    lappend meta [list leaf_cells_total [llength $leaf]] [list region_cells $kept] [list region_luts $nlut]

    # 3. DUT frame columns (vivado/region_check.tcl rule) and DUT cells outside the region
    set dcols [dict create]; set off_grid 0; set off_region 0; set ndut 0
    foreach c [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/*}] {
        incr ndut
        set s [get_sites -quiet -of_objects $c]
        if {$s eq ""} continue
        set t [get_property NAME [get_tiles -of_objects $s]]
        if {![dict exists $rtiles $t]} { incr off_region }
        set k [rc_key $t]
        if {$k eq ""} { incr off_grid; continue }
        dict set dcols $k 1
    }
    set dlist [lsort -dictionary [dict keys $dcols]]
    cd_say dut_primitives $ndut
    cd_say dut_columns [llength $dlist]
    cd_say dut_column_list $dlist
    cd_say dut_cells_off_grid $off_grid dut_cells_outside_region $off_region
    lappend meta [list dut_primitives $ndut] [list dut_columns [llength $dlist]] \
        [list dut_column_list $dlist] [list dut_cells_off_grid $off_grid] \
        [list dut_cells_outside_region $off_region]
    set pb [get_pblocks -quiet pb_dut]
    if {[llength $pb]} { lappend meta [list pb_dut_grid_ranges [get_property GRID_RANGES $pb]] }

    # 4. nets with pips in region tiles (constant and clock nets included)
    set parents [lsort -unique [get_property PARENT [get_nets -hier -quiet]]]
    set emitted 0; set npips 0
    set drv_fallback {}; set lds_fallback {}
    foreach name $parents {
        set nobj [get_nets -quiet $name]
        if {[llength $nobj] == 0} continue
        set hit {}
        foreach p [get_pips -quiet -of_objects $nobj] {
            set slash [string first / $p]
            if {$slash < 0} continue
            if {[dict exists $rtiles [string range $p 0 [expr {$slash - 1}]]]} { lappend hit $p }
        }
        if {[llength $hit] == 0} continue
        set ty [get_property TYPE $nobj]
        # modes_board adaptation: a net endpoint can sit on a top-level port pin (no cell);
        # get_property NAME on an empty cell list errors.  Fall back to the pin names.
        set dpp [get_pins -quiet -leaf -of_objects $nobj -filter {DIRECTION == OUT}]
        set dcc [get_cells -quiet -of_objects $dpp]
        if {[llength $dcc]} {
            set drv [lsort -unique [get_property NAME $dcc]]
        } elseif {[llength $dpp]} {
            set drv [lsort -unique [get_property NAME $dpp]]
            lappend drv_fallback $name
        } else {
            set drv {}
            lappend drv_fallback $name
        }
        set lpp [get_pins -quiet -leaf -of_objects $nobj -filter {DIRECTION == IN}]
        set lcc [get_cells -quiet -of_objects $lpp]
        if {[llength $lcc]} {
            set lds [lsort -unique [get_property NAME $lcc]]
        } elseif {[llength $lpp]} {
            set lds [lsort -unique [get_property NAME $lpp]]
            lappend lds_fallback $name
        } else {
            set lds {}
            lappend lds_fallback $name
        }
        puts $fh(pips) "NET\t$name\t$ty\t{$drv}\t{$lds}"
        foreach p $hit { puts $fh(pips) "PIP\t$name\t$p" }
        incr emitted; incr npips [llength $hit]
    }
    cd_say nets_parents [llength $parents] emitted $emitted pips $npips
    cd_say drv_fallback_nets [llength $drv_fallback] lds_fallback_nets [llength $lds_fallback]
    foreach fn $drv_fallback { cd_say drv_fallback $fn }
    foreach fn $lds_fallback { cd_say lds_fallback $fn }
    lappend meta [list drv_fallback_nets [llength $drv_fallback]] [list lds_fallback_nets [llength $lds_fallback]]
    lappend meta [list net_parents [llength $parents]] [list nets_emitted $emitted] [list pips_emitted $npips]

    foreach kv $meta { puts $fh(meta) "[lindex $kv 0]\t[lindex $kv 1]" }
    foreach k [array names fh] { close $fh($k) }
}

if {[info exists argv] && [llength $argv] >= 2} {
    set regions [lindex $argv 2]
    if {$regions eq ""} { set regions {X0Y1} }
    if {[catch { census_dump [lindex $argv 0] [lindex $argv 1] $regions } err]} {
        cd_say done FAIL [string map {"\n" " | "} $err]
        exit 1
    }
    cd_say done ok
}

# Post-route region check of the TMR-D diagnostic build (task 20261121-tmr-d1).
# Copy of vivado/region_check_tmr.tcl plus the observer checks required by task card
# §2.6: group d = u_dut/u_tmr/u_obs, pb_tmr_diag = CLOCKREGION_X1Y6.  Sourced by
# build_cseu_tmrd.tcl on the routed design, or standalone on a routed checkpoint;
# writes <out>/region_check.txt
# and prints "REGION_CHECK <name> <value>" lines.  Same frame-column rule and the same
# foreign/interface accounting as vivado/region_check_rsr.tcl (rsr-v0; not modified);
# the DUT now spans four clock regions, so the checks are per-domain:
#
#   dut_columns / dut_column_list   union of the frame columns holding u_dut/* cells
#                                   (pb_dut_a X0Y0, pb_dut_b X0Y1, pb_dut_c X0Y5,
#                                   pb_tmr_vot X0Y6 -- the four measured-clean regions)
#   shared_cell_columns             columns that also hold a non-DUT cell            -> 0
#   dut_srl / dut_lutram / dut_dsp / dut_bram                                       -> 0
#   tmr_iter_hier                   cordic_sin_iter instances under u_dut            -> 39
#   tmr_voter_hier                  tmr_voter instances under u_dut                  -> 14
#   tmr_cells_{a,b,c,v,s,d}         placed primitives per placement group:
#                                   a/b/c = u_dut/*gen_dom[0/1/2]*, v = *gen_vot*,
#                                   s = every other u_dut cell (fold distribution,
#                                   output aggregation), d = u_obs -- all > 0
#   tmrd_obs_cells / tmrd_obs_outside_columns / tmrd_diag_foreign_cells
#                                   u_obs containment: its cells only in X1Y6 columns
#                                   and no non-u_obs cell in X1Y6 columns          -> >0 / 0 / 0
#   tmr_shared_columns              occupied columns shared by two pblock groups
#                                   (a|b|c|vot-region; v and s share pb_tmr_vot by
#                                   design)                                          -> 0
#   tmr_cross_domain_nets           routed nets whose leaf pins sit in two different
#                                   domains only (a design error: domains may meet
#                                   only through voters / the shared surface)        -> 0
#   tmr_domain_escape_{pips,nets}   single-domain nets (all leaf pins in domain d)
#                                   with CLB/INT PIPs outside d's clock-region columns -> 0
#   tmr_vot_escape_{pips,nets}      pure voter/shared nets (leaf pins only in v/s)
#                                   with PIPs outside X0Y6's columns                 -> 0
#   foreign_pips_*                  unchanged: PIPs of nets with no DUT pin in DUT columns -> 0
#
# A frame column is (clock-region row, CLB/INT tile column); see region_check_rsr.tcl.
# Escape checks use the whole clock region's CLB/INT columns (not only occupied ones),
# so a domain net may use any routing of its own region but none of the others.
# Vivado 2018.3 runs Tcl 8.5: no dict merge, no lmap.
proc rc_say {fh k v} { puts "REGION_CHECK $k $v"; puts $fh "$k\t$v" }

proc rc_key {tile} {
    if {![regexp {^(CLBL[LM]_[LR]|INT_[LR])_X(\d+)Y(\d+)$} $tile -> type x y]} { return "" }
    return "[expr {$y / 50}]:$x"
}

# cell or pin name -> placement group: a/b/c domain, v voter, s shared u_dut surface,
# d observer (u_obs), "" non-DUT
proc tmr_group {name} {
    if {![string match u_dut/* $name]} { return "" }
    if {[regexp {gen_dom\[0\]} $name]} { return a }
    if {[regexp {gen_dom\[1\]} $name]} { return b }
    if {[regexp {gen_dom\[2\]} $name]} { return c }
    if {[regexp {u_obs} $name]}      { return d }
    if {[regexp {gen_vot|u_vot_out} $name]}    { return v }
    return s
}

# Tc2/TMR12 intentional cross-domain voter-input nets: a domain stage/fold register
# fans out to the three domain-owned voter copies.  These are separately counted.
proc tmr12_stage_driver {p} {
    if {[regexp {gen_dom\[[012]\]\.gen_st\[[0-9]+\]\.u_iter/.*/Q$} $p]} { return 1 }
    if {[regexp {gen_dom\[[012]\]\.(fz_reg(\[[0-9]+\])?|fneg_reg|fv_reg)/Q$} $p]} { return 1 }
    return 0
}
proc tmr12_voter_pin {p} {
    if {[regexp {gen_dom\[[012]\]\.u_vot0/} $p]} { return 1 }
    if {[regexp {gen_dom\[[012]\]\.gen_vot\[[0-9]+\]\.gen_(mid|final|trim1|trim11)\.u_vot/} $p]} { return 1 }
    return 0
}

proc region_check_tc2d {out} {
    set fh [open [file join $out region_check.txt] w]
    set dut_cells [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/*}]
    set oth_cells [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME !~ u_dut/* && PRIMITIVE_LEVEL != MACRO}]
    rc_say $fh dut_primitives [llength $dut_cells]
    set dcols [dict create]
    set dut_off_grid 0
    # occupied frame columns per pblock group: a, b, c and vot (v+s cells merge into vot)
    set gcols [dict create]
    foreach gk {a b c vot diag} { dict set gcols $gk [dict create] }
    set gcells [dict create]
    foreach gk {a b c v s d} { dict set gcells $gk 0 }
    foreach c $dut_cells {
        set g [tmr_group $c]
        dict incr gcells $g
        set s [get_sites -quiet -of_objects $c]
        if {$s eq ""} continue
        set k [rc_key [get_tiles -of_objects $s]]
        if {$k eq ""} { incr dut_off_grid; puts $fh "dut_cell_off_grid\t$c\t$s"; continue }
        dict set dcols $k 1
        # voter and shared cells share one pblock; observer cells form group diag
        if {$g eq "v" || $g eq "s"} { set pg vot } elseif {$g eq "d"} { set pg diag } else { set pg $g }
        set inner [dict get $gcols $pg]
        dict set inner $k 1
        dict set gcols $pg $inner
    }
    rc_say $fh dut_columns [dict size $dcols]
    rc_say $fh dut_column_list [lsort -dictionary [dict keys $dcols]]
    rc_say $fh dut_cells_off_grid $dut_off_grid
    foreach gk {a b c v s d} { rc_say $fh tmr_cells_$gk [dict get $gcells $gk] }
    # report-only (task d2r): the frame columns occupied by each pblock group
    foreach gk {a b c vot} {
        rc_say $fh tmr_group_cols_$gk [lsort -dictionary [dict keys [dict get $gcols $gk]]]
    }
    # pblock-group column sets: gcols already holds the five groups a, b, c, vot, diag
    set pgcols [dict create]
    foreach gk {a b c vot diag} { dict set pgcols $gk [dict get $gcols $gk] }
    # pairwise column overlap between the four pblock groups
    set shared [dict create]
    foreach c $oth_cells {
        set s [get_sites -quiet -of_objects $c]
        if {$s eq ""} continue
        set k [rc_key [get_tiles -of_objects $s]]
        if {$k ne "" && [dict exists $dcols $k]} { dict set shared $k 1; puts $fh "shared_cell\t$k\t$c\t$s" }
    }
    rc_say $fh shared_cell_columns [dict size $shared]
    set pshared [dict create]
    foreach {g1 g2} {a b a c a vot a diag b c b vot b diag c vot c diag vot diag} {
        foreach k [dict keys [dict get $pgcols $g1]] {
            if {[dict exists [dict get $pgcols $g2] $k]} {
                dict set pshared $k 1
                puts $fh "tmr_pblock_shared_column\t$g1\t$g2\t$k"
            }
        }
    }
    rc_say $fh tmr_shared_columns [dict size $pshared]
    rc_say $fh dut_srl    [llength [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/* && REF_NAME =~ SRL*}]]
    rc_say $fh dut_lutram [llength [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/* && (REF_NAME =~ RAM* || PRIMITIVE_GROUP == DMEM)}]]
    rc_say $fh dut_dsp    [llength [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/* && REF_NAME =~ DSP*}]]
    rc_say $fh dut_bram   [llength [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/* && PRIMITIVE_GROUP == BLOCKRAM}]]
    rc_say $fh tmr_iter_hier   [llength [get_cells -hierarchical -quiet -filter {NAME =~ u_dut/* && REF_NAME =~ cordic_sin_iter*}]]
    set voter_insts [get_cells -hierarchical -quiet -filter {NAME =~ u_dut/* && REF_NAME =~ tmr_voter*}]
    rc_say $fh tmr_voter_hier  [llength $voter_insts]
    set bcnt [dict create]
    for {set bi 0} {$bi <= 12} {incr bi} { dict set bcnt $bi 0 }
    set terminal_voters 0
    set vf [open [file join $out region_tmr_voter_instances.txt] w]
    foreach c [lsort $voter_insts] {
        set bi -1
        if {[regexp {u_vot_out$} $c]} {
            incr terminal_voters
        } elseif {[regexp {gen_dom\[[012]\]\.u_vot0$} $c]} {
            set bi 0
        } elseif {[regexp {gen_dom\[[012]\]\.gen_vot\[([0-9]+)\]\.gen_(mid|final|trim1|trim11)\.u_vot$} $c -> vv gg]} {
            set bi $vv
        }
        if {$bi >= 0 && [dict exists $bcnt $bi]} {
            dict incr bcnt $bi
            puts $vf "boundary	$bi	$c"
        } elseif {[regexp {u_vot_out$} $c]} {
            puts $vf "terminal	-	$c"
        } else {
            puts $vf "unclassified	-	$c"
        }
    }
    close $vf
    for {set bi 0} {$bi <= 12} {incr bi} { rc_say $fh tmr_voters_boundary_$bi [dict get $bcnt $bi] }
    rc_say $fh tmr_terminal_voter_hier $terminal_voters

    # ---- clock-region column sets for the escape/containment checks (whole regions) ----
    set region_cols [dict create]
    foreach r {X0Y0 X0Y1 X0Y5 X0Y6 X1Y6} {
        set cs {}
        foreach t [get_tiles -of_objects [get_clock_regions $r]] {
            if {[regexp {^(CLBL[LM]_[LR]|INT_[LR])_X(\d+)Y(\d+)$} $t -> _ty x y]} {
                lappend cs "[expr {$y / 50}]:$x"
            }
        }
        dict set region_cols $r [lsort -unique $cs]
        rc_say $fh tmr_region_cols_$r [llength [dict get $region_cols $r]]
    }

    # TMR-D containment (task card §2.6): every u_obs cell inside pb_tmr_diag's columns
    # (X1Y6) and no non-u_obs cell in those columns.
    set obs_cells [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/*u_obs*}]
    rc_say $fh tmrd_obs_cells [llength $obs_cells]
    set diag_cols [dict get $region_cols X1Y6]
    set obs_out 0
    set obs_unpl_const 0
    foreach c $obs_cells {
        set s [get_sites -quiet -of_objects $c]
        if {$s eq ""} {
            # d2r: unplaced GND/VCC constant cells under u_obs are listed under
            # tmrd_obs_unplaced_const and are NOT "outside the pblock"; any other
            # unplaced cell still counts in tmrd_obs_outside_columns.
            set r [get_property REF_NAME $c]
            if {$r eq "GND" || $r eq "VCC"} {
                incr obs_unpl_const; puts $fh "tmrd_obs_unplaced_const\t$c"
            } else {
                incr obs_out; puts $fh "tmrd_obs_unplaced\t$c"
            }
            continue
        }
        set k [rc_key [get_tiles -of_objects $s]]
        if {$k ni $diag_cols} { incr obs_out; puts $fh "tmrd_obs_outside\t$c\t$k" }
    }
    rc_say $fh tmrd_obs_outside_columns $obs_out
    rc_say $fh tmrd_obs_unplaced_const $obs_unpl_const
    set fdiag 0
    foreach c $oth_cells {
        set s [get_sites -quiet -of_objects $c]
        if {$s eq ""} continue
        set k [rc_key [get_tiles -of_objects $s]]
        if {$k ne "" && $k in $diag_cols} { incr fdiag; puts $fh "tmrd_diag_foreign_cell\t$c\t$k" }
    }
    rc_say $fh tmrd_diag_foreign_cells $fdiag

    # ---- net classification ----
    set foreign 0; set iface 0; set dut_off 0
    set dutoff_reg [dict create]
    set fpip [dict create]; set ipip [dict create]; set fnet [dict create]; set inet [dict create]
    set iclk 0
    set xdom_nets 0; set xdom_pips 0
    set ixdom_nets 0; set ixdom_pips 0; set ixnet [dict create]
    set esc_pips 0; set esc_nets [dict create]
    set vesc_pips 0; set vesc_nets [dict create]
    set desc_pips 0; set desc_nets [dict create]
    foreach n [get_nets -hierarchical -quiet -filter {TYPE != POWER && TYPE != GROUND && ROUTE_STATUS == ROUTED}] {
        set nd 0; set no 0
        set classes [dict create]
        foreach p [get_pins -quiet -leaf -of_objects $n] {
            if {[string match u_dut/* $p]} { incr nd } else { incr no }
            set g [tmr_group $p]
            if {$g eq ""} { set g h }
            dict set classes $g 1
        }
        set par [get_property -quiet PARENT $n]
        if {$par eq ""} { set par $n }
        set isclk [expr {[get_property -quiet TYPE $n] eq "GLOBAL_CLOCK"}]
        # TMR isolation classes of this net
        set doms {}
        foreach g {a b c} { if {[dict exists $classes $g]} { lappend doms $g } }
        set has_v [dict exists $classes v]; set has_s [dict exists $classes s]
        set has_h [dict exists $classes h]; set has_d [dict exists $classes d]
        # an observer tap is a domain net that also reaches u_obs: it is neither a pure
        # domain net (has_d) nor cross-domain (still <=1 of a/b/c), same standing as a
        # voter-interface net -- the taps are the design intent of TMR-D.
        set pure_dom [expr {[llength $doms] > 0 && !$has_v && !$has_s && !$has_h && !$has_d}]
        set xdom_dom [expr {[llength $doms] > 0 && !$has_v && !$has_s && !$has_h}]
        set pure_vot [expr {[llength $doms] == 0 && ($has_v || $has_s) && !$has_h && !$has_d}]
        set pure_diag [expr {[llength $doms] == 0 && !$has_v && !$has_s && !$has_h && $has_d}]
        # this net's CLB/INT pips grouped by frame-column key
        set pipcols [dict create]
        foreach p [get_pips -quiet -of_objects $n] {
            set k [rc_key [lindex [split $p /] 0]]
            if {$k eq ""} continue
            if {![dict exists $pipcols $k]} { dict set pipcols $k {} }
            set cur [dict get $pipcols $k]
            lappend cur $p
            dict set pipcols $k $cur
        }
        if {$xdom_dom} {
            if {[llength $doms] > 1} {
                set ndrv 0; set drvok 0; set badload 0
                foreach p [get_pins -quiet -leaf -of_objects $n] {
                    if {[get_property -quiet DIRECTION $p] eq "OUT"} {
                        incr ndrv
                        if {[tmr12_stage_driver $p]} { set drvok 1 }
                    } elseif {[string match "u_dut/u_tmr/u_obs/*" $p]} {
                        # watch-only observer tap: not part of the data-plane voter-input rule
                    } elseif {![tmr12_voter_pin $p]} {
                        set badload 1
                    }
                }
                if {$ndrv == 1 && $drvok && !$badload} {
                    incr ixdom_nets
                    dict incr ixnet $par
                    puts $fh "tmr_voter_input_xdomain_net\t$par\t[join $doms {}]"
                    foreach {k ps} $pipcols { incr ixdom_pips [llength $ps] }
                } else {
                    incr xdom_nets
                    puts $fh "tmr_cross_domain_net\t$par\t[join $doms {}]"
                    foreach {k ps} $pipcols { incr xdom_pips [llength $ps] }
                }
            } elseif {!$has_d} {
                set d [lindex $doms 0]
                set rname [expr {$d eq "a" ? "X0Y0" : $d eq "b" ? "X0Y1" : "X0Y5"}]
                set allowed [dict get $region_cols $rname]
                foreach {k ps} $pipcols {
                    if {$k in $allowed} continue
                    incr esc_pips [llength $ps]
                    dict incr esc_nets $par
                    foreach p $ps { puts $fh "tmr_domain_escape_pip\t$par\t$d\t$k\t$p" }
                }
            }
        } elseif {$pure_vot} {
            set allowed [dict get $region_cols X0Y6]
            foreach {k ps} $pipcols {
                if {$k in $allowed} continue
                incr vesc_pips [llength $ps]
                dict incr vesc_nets $par
                foreach p $ps { puts $fh "tmr_vot_escape_pip\t$par\t$k\t$p" }
            }
        } elseif {$pure_diag} {
            set allowed [dict get $region_cols X1Y6]
            foreach {k ps} $pipcols {
                if {$k in $allowed} continue
                incr desc_pips [llength $ps]
                dict incr desc_nets $par
                foreach p $ps { puts $fh "tmrd_diag_escape_pip\t$par\t$k\t$p" }
            }
        }
        # foreign / interface accounting, unchanged from region_check_rsr.tcl
        foreach p [get_pips -quiet -of_objects $n] {
            set k [rc_key [lindex [split $p /] 0]]
            if {$k eq ""} {
                if {$nd > 0 && $no == 0} {
                    incr dut_off
                    # d2r report-only: off-grid pips are clock-spine (BRKH) tiles with no
                    # clock region of their own; attribute them by the clock region(s)
                    # of the net's pin groups -- a=X0Y0 b=X0Y1 c=X0Y5 v/s=X0Y6 d=X1Y6.
                    set lbls {}
                    foreach g [lsort [dict keys $classes]] {
                        lappend lbls [expr {$g eq "a" ? "X0Y0" : $g eq "b" ? "X0Y1" : \
                                            $g eq "c" ? "X0Y5" : ($g eq "v" || $g eq "s") ? "X0Y6" : \
                                            $g eq "d" ? "X1Y6" : "?"}]
                    }
                    dict incr dutoff_reg [join [lsort -unique $lbls] +]
                }
                continue
            }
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
    rc_say $fh tmr_cross_domain_nets $xdom_nets
    rc_say $fh tmr_cross_domain_pips $xdom_pips
    rc_say $fh tmr_voter_input_xdomain_nets $ixdom_nets
    rc_say $fh tmr_voter_input_xdomain_pips $ixdom_pips
    rc_say $fh tmr_domain_escape_pips $esc_pips
    rc_say $fh tmr_domain_escape_nets [dict size $esc_nets]
    rc_say $fh tmr_vot_escape_pips $vesc_pips
    rc_say $fh tmr_vot_escape_nets [dict size $vesc_nets]
    rc_say $fh tmrd_diag_escape_pips $desc_pips
    rc_say $fh tmrd_diag_escape_nets [dict size $desc_nets]
    rc_say $fh foreign_pips_in_dut_columns $foreign
    rc_say $fh iface_pips_in_dut_columns $iface
    rc_say $fh dut_pips_outside_grid $dut_off
    set rtxt {}
    foreach r [lsort -dictionary [dict keys $dutoff_reg]] {
        lappend rtxt "$r:[dict get $dutoff_reg $r]"
    }
    rc_say $fh dut_pips_outside_grid_by_clkregion [join $rtxt " "]
    rc_say $fh foreign_pips_unique [dict size $fpip]
    rc_say $fh foreign_nets [dict size $fnet]
    rc_say $fh iface_pips_unique [dict size $ipip]
    rc_say $fh iface_nets [dict size $inet]
    rc_say $fh iface_pips_clock $iclk
    close $fh
    foreach {name d} [list region_foreign_nets.txt $fnet region_iface_nets.txt $inet \
                        region_tmr_escape_nets.txt $esc_nets region_tmr_vot_escape_nets.txt $vesc_nets \
                        region_tmr_voter_input_xdomain_nets.txt $ixnet] {
        set g [open [file join $out $name] w]
        foreach {net cnt} [dict get $d] { puts $g "$cnt\t$net" }
        close $g
    }
}

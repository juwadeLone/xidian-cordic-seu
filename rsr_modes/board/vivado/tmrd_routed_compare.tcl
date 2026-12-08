# Routed cell-by-cell comparison of the TMR-HV clean build against the TMR-HV-D
# diagnostic build (modes_board Stage 4A).  The only intended difference between
# cordic_tmr_modes and cordic_tmr_modes_diag is the watch-only observer, so every
# primitive under u_dut -- excluding the u_obs subtree and GND/VCC constants --
# must exist in BOTH checkpoints with the same REF_NAME and the same LUT INIT.
#
#   vivado -mode batch -nojournal -log <out>/tmrd_routed_compare.log \
#          -source vivado/tmrd_routed_compare.tcl \
#          -tclargs <clean_routed.dcp> <tmrd_routed.dcp> <out_dir>
#
# Writes <out_dir>/tmrd_routed_cmp.txt (summary + TC2D_ROUTED_CMP-style result
# lines) and <out_dir>/tmrd_routed_diffs.txt (empty when the diff is zero).
# Prints "TMRD_ROUTED_CMP ... done ok|FAIL".  Vivado 2018.3 runs Tcl 8.5.
lassign $argv cleandcp tmrddcp out
file mkdir $out
set logf [open [file join $out tmrd_routed_cmp.txt] w]
proc say {args} {
    global logf
    set line "TMRD_ROUTED_CMP [join $args { }]"
    puts $line
    puts $logf $line
    flush stdout
    flush $logf
}
set diffs [open [file join $out tmrd_routed_diffs.txt] w]

# u_dut primitives, excluding the observer subtree and constant cells.
set cellfilt {IS_PRIMITIVE && NAME =~ u_dut/* && NAME !~ *u_obs* && REF_NAME != GND && REF_NAME != VCC}

proc cell_sig {c} {
    set r [get_property REF_NAME $c]
    if {[string match LUT* $r]} { return "$r [get_property INIT $c]" }
    return $r
}

if {[catch {
    foreach {tag d} [list clean $cleandcp tmrd $tmrddcp] {
        if {![file exists $d]} { error "$tag DCP does not exist: $d" }
        say input $tag $d sha256 [lindex [exec sha256sum $d] 0]
    }

    # ---- phase 1: clean reference map ----
    open_checkpoint $cleandcp
    set refmap [dict create]
    foreach c [get_cells -hierarchical -quiet -filter $cellfilt] {
        # NB: Vivado cell "objects" stringify to "null" after close_design;
        # format %s forces a plain Tcl string so the key survives phase 1.
        dict set refmap [format %s $c] [cell_sig $c]
    }
    set clean_gnd [llength [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/* && REF_NAME == GND}]]
    set clean_vcc [llength [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/* && REF_NAME == VCC}]]
    say clean_cells [dict size $refmap] "const_cells_under_u_dut gnd=$clean_gnd vcc=$clean_vcc"
    close_design

    # ---- phase 2: tmrd map and diff ----
    open_checkpoint $tmrddcp
    set d2map [dict create]
    foreach c [get_cells -hierarchical -quiet -filter $cellfilt] {
        dict set d2map [format %s $c] [cell_sig $c]
    }
    set obs_cells [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ *u_obs*}]
    set tmrd_gnd [llength [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/* && REF_NAME == GND}]]
    set tmrd_vcc [llength [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/* && REF_NAME == VCC}]]
    say tmrd_cells [dict size $d2map] tmrd_u_obs_cells [llength $obs_cells] \
        "const_cells_under_u_dut gnd=$tmrd_gnd vcc=$tmrd_vcc"

    set n_missing 0; set n_extra 0; set n_mismatch 0; set n_ok 0
    dict for {c sig} $refmap {
        if {![dict exists $d2map $c]} {
            incr n_missing; puts $diffs "missing_in_tmrd\t$c\t$sig"
        } elseif {[dict get $d2map $c] ne $sig} {
            incr n_mismatch; puts $diffs "sig_mismatch\t$c\tclean:$sig\ttmrd:[dict get $d2map $c]"
        } else { incr n_ok }
    }
    dict for {c sig} $d2map {
        if {![dict exists $refmap $c]} { incr n_extra; puts $diffs "extra_in_tmrd\t$c\t$sig" }
    }
    say cells_ok $n_ok missing $n_missing extra $n_extra mismatch $n_mismatch

    # ---- phase 3: every u_obs input must be driven by a live domain boundary
    #      source or a constant (restored from tc2d_routed_compare.tcl Phase 3).
    #      Legal drivers: gen_dom[d].gen_st[k].u_st/q_*_reg*/Q,
    #      gen_dom[d].g_r0t.r0c_reg*/Q, gen_dom[d].g_r0*/*_reg*/Q (boundary-0
    #      fields, TRIM=0/1), gen_dom[d].u_round/* (boundary-13 cone), or a
    #      GND/VCC constant cell.  clk/ce/clr observer control inputs excluded.
    set obs_in_ok 0; set obs_in_const 0; set obs_in_bad 0
    set seen_nets [dict create]
    foreach ip [get_pins -hierarchical -quiet -filter {DIRECTION == IN && NAME =~ u_dut/u_obs/*}] {
        # only the u_obs instance's own port pins (parent cell == u_dut/u_obs);
        # internal observer-cell load pins share the same nets and are skipped
        # so each boundary net is audited exactly once.
        set ipc [get_cells -quiet -of_objects $ip]
        if {[format %s $ipc] ne "u_dut/u_obs"} continue
        set ipn [format %s $ip]
        # observer control pins are excluded: */clk, */ce, */clr (and obs_clr)
        if {[string match "*/clk" $ipn] || [string match "*/ce" $ipn] || \
            [string match "*/clr" $ipn] || [string match "*/obs_clr" $ipn]} continue
        set n [get_nets -quiet -of_objects $ip]
        if {$n eq ""} { continue }
        set nk [format %s $n]
        if {[dict exists $seen_nets $nk]} continue
        dict set seen_nets $nk 1
        # gather drivers: OUT/INOUT pins on the net that are not inside u_obs
        set drivers [list]
        foreach dp [get_pins -quiet -leaf -of_objects $n -filter {DIRECTION == OUT || DIRECTION == INOUT}] {
            set dcn [format %s [get_cells -quiet -of_objects $dp]]
            if {$dcn eq "" || [string match "*u_obs*" $dcn]} continue
            lappend drivers $dp $dcn
        }
        if {[llength $drivers] == 0} {
            incr obs_in_bad
            puts $diffs "obs_in_no_driver\t$nk\tpin=$ipn"
            continue
        }
        set allok 1
        foreach {dp dcn} $drivers {
            set dc [get_cells -quiet -of_objects $dp]
            set dref [get_property -quiet REF_NAME $dc]
            set dpn [format %s $dp]
            set leaf [lindex [split $dpn /] end]
            if {$dref eq "GND" || $dref eq "VCC"} { continue }
            set legal 0
            if {[string match "Q*" $leaf] &&
                ([string match "u_dut/gen_dom*.u_st/q_*_reg*" $dcn] ||
                 [string match "u_dut/gen_dom*.g_r0t.r0c_reg*" $dcn] ||
                 [string match "u_dut/gen_dom*.g_r0*/*_reg*" $dcn])} {
                set legal 1
            }
            if {[string match "u_dut/gen_dom*.u_round/*" $dcn]} { set legal 1 }
            # cand[d][0] is i_valid passed straight through u_round from domain d's boundary-12 voter
            if {[string match "u_dut/gen_dom*.g_v12*.u_vot/*" $dcn]} { set legal 1 }
            if {!$legal} {
                set allok 0
                puts $diffs "obs_in_bad_driver\t$nk\tdriver=$dcn/$leaf\tload=$ipn"
            }
        }
        if {$allok} {
            # constant-only drivers -> obs_in_const, else obs_in_ok
            set hasconst 0; set haslive 0
            foreach {dp dcn} $drivers {
                set dref [get_property -quiet REF_NAME [get_cells -quiet -of_objects $dp]]
                if {$dref eq "GND" || $dref eq "VCC"} { set hasconst 1 } else { set haslive 1 }
            }
            if {$haslive} { incr obs_in_ok } else { incr obs_in_const }
        } else { incr obs_in_bad }
    }
    say obs_in_ok $obs_in_ok obs_in_const $obs_in_const obs_in_bad $obs_in_bad

    set ok [expr {$n_missing == 0 && $n_extra == 0 && $n_mismatch == 0 && $obs_in_bad == 0}]
    say only_clean $n_missing only_tmrd $n_extra init_diff $n_mismatch \
        obs_in_bad $obs_in_bad \
        done [expr {$ok ? "ok" : "FAIL"}]
    close_design
    close $logf; close $diffs
    if {!$ok} { exit 1 }
} err]} {
    say done FAIL [string map {"\n" " | "} $err]
    close $logf; close $diffs
    exit 1
}

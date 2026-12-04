# Post-route region check + v4 architectural physical closure audit for RSR-v4P v4.
proc rc_say {fh k v} { puts "REGION_CHECK $k $v"; puts $fh "$k\t$v" }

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
    rc_say $fh rsr_stage_hier [llength [get_cells -hierarchical -quiet -filter {NAME =~ u_dut/* && REF_NAME =~ rsr_v4p_v4_stage*}]]
    rc_say $fh rsr_v4p_ctrl   [llength [get_cells -hierarchical -quiet -filter {NAME =~ u_dut/u_ctrl && REF_NAME =~ rsr_v4p_v4_ctrl*}]]
    rc_say $fh rsr_out_lanes  [llength [get_cells -hierarchical -quiet -filter {NAME =~ u_dut/g_out*.u_out && REF_NAME =~ rsr_v4p_v4_out_lane*}]]

    # ---- v4 Physical Closure Audit ----
    # 1. ZERO u_ctrl/p_reg[*] pins feed directly into any g_st[*].u_st/* cells
    set pos_in_stage 0
    foreach pn [get_nets -quiet -of_objects [get_pins -quiet u_dut/u_ctrl/p_reg*/Q]] {
        foreach lp [get_pins -quiet -leaf -of_objects $pn -filter {DIRECTION == IN && NAME =~ u_dut/g_st*.u_st/*}] {
            incr pos_in_stage
            puts $fh "v4_audit_pos_in_stage\t$pn\t$lp"
        }
    }
    rc_say $fh v4_audit_pos_pins_in_stages $pos_in_stage

    # 2. Pre-FF sq_q / vq_q decoupled from q_x/q_y/q_z for J=0..11 + Post-FF sq_out for J=12
    set sq_pre_ffs [llength [get_cells -hierarchical -quiet -filter {PRIMITIVE_GROUP == FLOP_LATCH && NAME =~ u_dut/g_st*.u_st/g_sq_pre.sq_q_reg*}]]
    set vq_pre_ffs [llength [get_cells -hierarchical -quiet -filter {PRIMITIVE_GROUP == FLOP_LATCH && NAME =~ u_dut/g_st*.u_st/g_sq_pre.vq_q_reg*}]]
    set qv_ffs     [llength [get_cells -hierarchical -quiet -filter {PRIMITIVE_GROUP == FLOP_LATCH && NAME =~ u_dut/g_st*.u_st/q_v_reg*}]]
    set q_to_sq_shared 0
    for {set st 0} {$st < 12} {incr st} {
        set qcells [get_cells -hierarchical -quiet -filter "PRIMITIVE_GROUP == FLOP_LATCH && NAME =~ u_dut/g_st\\[$st\\].u_st/q_*_reg*"]
        foreach qc $qcells {
            set qn [get_nets -quiet -of_objects [get_pins -quiet $qc/Q]]
            foreach lp [get_pins -quiet -leaf -of_objects $qn -filter {DIRECTION == IN}] {
                if {[string match "*sq_q*" $lp] || [string match "*sq_out*" $lp] || [string match "*vq_q*" $lp]} {
                    incr q_to_sq_shared
                    puts $fh "v4_audit_q_to_sq_shared\t$qc\t$lp"
                }
            }
        }
    }
    rc_say $fh v4_audit_pre_sq_q_ffs      $sq_pre_ffs
    rc_say $fh v4_audit_pre_vq_q_ffs      $vq_pre_ffs
    rc_say $fh v4_audit_q_v_ffs           $qv_ffs
    rc_say $fh v4_audit_q_to_sq_shared    $q_to_sq_shared

    # 3. Output TMR lanes (3 independent lanes, 36 sin_q + 3 valid_q = 39 FFs)
    set out_sin_ffs [llength [get_cells -hierarchical -quiet -filter {PRIMITIVE_GROUP == FLOP_LATCH && NAME =~ u_dut/g_out*.u_out/sin_q_reg*}]]
    set out_val_ffs [llength [get_cells -hierarchical -quiet -filter {PRIMITIVE_GROUP == FLOP_LATCH && NAME =~ u_dut/g_out*.u_out/valid_q_reg*}]]
    rc_say $fh v4_audit_out_tmr_sin_ffs   $out_sin_ffs
    rc_say $fh v4_audit_out_tmr_val_ffs   $out_val_ffs

    # 4. ob_vec, ksel, sa_o, sq_out_o kept nets across all 13 stages
    set ob_nets [llength [get_nets -quiet u_dut/ob_vec*]]
    set all_st_nets [get_nets -hierarchical -quiet -filter {NAME =~ u_dut/g_st*.u_st/*}]
    set ksel_nets 0; set sa_nets 0; set sq_nets 0
    foreach n $all_st_nets {
        set tail [lindex [split $n /] end]
        if {[regexp {(^|\.)ksel(_k|_b0)?(\[\d+\])?$} $tail]} { incr ksel_nets }
        if {[regexp {^sa_o\[\d+\]$} $tail]}                   { incr sa_nets }
        if {[regexp {^sq_out_o\[\d+\]$} $tail]}               { incr sq_nets }
    }
    rc_say $fh v4_audit_ob_vec_nets $ob_nets
    rc_say $fh v4_audit_ksel_nets   $ksel_nets
    rc_say $fh v4_audit_sa_nets     $sa_nets
    rc_say $fh v4_audit_sq_out_nets $sq_nets

    # 5. Independent pre-fold reference registers sq_r0_q_reg[0..9] and v_r0_q_reg
    set sq_r0_ffs [llength [get_cells -hierarchical -quiet -filter {PRIMITIVE_GROUP == FLOP_LATCH && NAME =~ u_dut/sq_r0_q_reg*}]]
    set v_r0_ffs  [llength [get_cells -hierarchical -quiet -filter {PRIMITIVE_GROUP == FLOP_LATCH && NAME =~ u_dut/v_r0_q_reg*}]]
    set z0_ffs    [llength [get_cells -hierarchical -quiet -filter {PRIMITIVE_GROUP == FLOP_LATCH && NAME =~ u_dut/z0_reg*}]]
    set v0_ffs    [llength [get_cells -hierarchical -quiet -filter {PRIMITIVE_GROUP == FLOP_LATCH && NAME =~ u_dut/v0_reg*}]]
    rc_say $fh v4_audit_sq_r0_q_ffs $sq_r0_ffs
    rc_say $fh v4_audit_v_r0_q_ffs  $v_r0_ffs
    rc_say $fh v4_audit_z0_ffs      $z0_ffs
    rc_say $fh v4_audit_v0_ffs      $v0_ffs

    # 6. Post-MUX operand dual-load check (mx/my/mz feeds BOTH sa_o AND datapath on stages 2, 7, 12)
    set checked_a 0; set covered_a 0
    foreach st {2 7 12} {
        set pref "u_dut/g_st\[$st\].u_st/"
        foreach n $all_st_nets {
            if {[string first $pref $n] != 0} continue
            if {![regexp {/(g_in[123]\.)?m[xyz]\[} $n]} continue
            incr checked_a
            set lds [get_pins -quiet -leaf -of_objects $n -filter {DIRECTION == IN}]
            set has_sa 0; set has_dp 0
            foreach lp $lds {
                set cn [get_property NAME [get_cells -of_objects $lp]]
                if {[string match "*sa_o*" $cn]} { set has_sa 1 } else { set has_dp 1 }
            }
            if {$has_sa && $has_dp} { incr covered_a }
        }
    }
    rc_say $fh v4_audit_post_mux_checked $checked_a
    rc_say $fh v4_audit_post_mux_dual_load $covered_a

    # 7. Foreign & interface PIP isolation check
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

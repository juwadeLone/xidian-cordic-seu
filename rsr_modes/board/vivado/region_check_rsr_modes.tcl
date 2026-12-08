# Post-route region check + physical closure audit of the RSR modes board build
# (modes_board Stage 4A).  Combines vivado/region_check.tcl (frame columns,
# foreign/interface PIPs) with the RSR-v4P v4 audit of
# rsr_v4p/board_v4/vivado/region_check_rsr_v4p_v4.tcl, re-targeted at the
# cordic_rsr_modes hierarchy: u_dut/u_ctrl (rsr_modes_ctrl),
# u_dut/g_st[*].u_st (rsr_modes_stage), u_dut/g_out[*].u_out
# (rsr_modes_out_lane).
#
# Hard gates: shared_cell_columns==0, dut_cells_off_grid==0, dut_srl/lutram/dsp/
# bram==0, foreign_pips_in_dut_columns==0, v4_audit_pos_pins_in_stages==0,
# v4_audit_q_to_sq_shared==0.  Everything else is report-only.
proc rc_say {fh k v} { puts "REGION_CHECK $k $v"; puts $fh "$k\t$v" }

proc rc_key {tile} {
    if {![regexp {^(CLBL[LM]_[LR]|INT_[LR])_X(\d+)Y(\d+)$} $tile -> type x y]} { return "" }
    return "[expr {$y / 50}]:$x"
}

proc region_check_rsr_modes {out} {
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
    rc_say $fh rsr_stage_hier   [llength [get_cells -hierarchical -quiet -filter {NAME =~ u_dut/* && REF_NAME =~ rsr_modes_stage*}]]
    rc_say $fh rsr_ctrl_hier    [llength [get_cells -hierarchical -quiet -filter {NAME =~ u_dut/* && REF_NAME =~ rsr_modes_ctrl*}]]
    rc_say $fh rsr_outlane_hier [llength [get_cells -hierarchical -quiet -filter {NAME =~ u_dut/* && REF_NAME =~ rsr_modes_out_lane*}]]

    # ---- v4 physical closure audit (adapted to cordic_rsr_modes) ----
    # 1. ZERO u_ctrl position-register pins feed directly into any g_st[*].u_st/*
    #    cell input (pos reaches the stages only through top-level byp/ob_vec LUTs).
    set pos_in_stage 0
    set pos_drivers [get_pins -hierarchical -quiet -filter {NAME =~ u_dut/u_ctrl/p_reg*/Q}]
    rc_say $fh v4_audit_ctrl_pos_drivers [llength $pos_drivers]
    foreach pn $pos_drivers {
        foreach lp [get_pins -quiet -leaf -of_objects $pn -filter {DIRECTION == IN && NAME =~ u_dut/g_st*.u_st/*}] {
            incr pos_in_stage
            puts $fh "v4_audit_pos_in_stage\t$pn\t$lp"
        }
    }
    rc_say $fh v4_audit_pos_pins_in_stages $pos_in_stage

    # 2. Pre-FF sq_q / vq_q decoupled from q_x/q_y/q_z for every stage EXCEPT the
    #    last one (st < 12, J < NST-1, matching CR region_check_rsr_v4p_v4.tcl):
    #    the stage-12 (last) q_*_reg outputs legitimately feed the sq/vq signature
    #    cone.  No q_*_reg output net of stages 0..11 may touch an sq_q / sq_out /
    #    vq_q load pin.
    set sq_pre_ffs [llength [get_cells -hierarchical -quiet -filter {PRIMITIVE_GROUP == FLOP_LATCH && NAME =~ u_dut/g_st*.u_st/*sq_q_reg*}]]
    set vq_pre_ffs [llength [get_cells -hierarchical -quiet -filter {PRIMITIVE_GROUP == FLOP_LATCH && NAME =~ u_dut/g_st*.u_st/*vq_q_reg*}]]
    set q_to_sq_shared 0
    foreach qc [get_cells -hierarchical -quiet -filter {PRIMITIVE_GROUP == FLOP_LATCH && NAME =~ u_dut/g_st*.u_st/q_*_reg*}] {
        set qcn [format %s $qc]
        if {[regexp {g_st\[(\d+)\]} $qcn -> qj] && $qj >= 12} continue
        set qn [get_nets -quiet -of_objects [get_pins -quiet $qc/Q]]
        foreach lp [get_pins -quiet -leaf -of_objects $qn -filter {DIRECTION == IN}] {
            if {[string match "*sq_q*" $lp] || [string match "*sq_out*" $lp] || [string match "*vq_q*" $lp]} {
                incr q_to_sq_shared
                puts $fh "v4_audit_q_to_sq_shared\t$qc\t$lp"
            }
        }
    }
    rc_say $fh v4_audit_pre_sq_q_ffs   $sq_pre_ffs
    rc_say $fh v4_audit_pre_vq_q_ffs   $vq_pre_ffs
    rc_say $fh v4_audit_q_to_sq_shared $q_to_sq_shared

    # 3. Output lanes: 3 independent rsr_modes_out_lane (sin_q + valid_q each).
    set out_sin_ffs [llength [get_cells -hierarchical -quiet -filter {PRIMITIVE_GROUP == FLOP_LATCH && NAME =~ u_dut/g_out*.u_out/sin_q_reg*}]]
    set out_val_ffs [llength [get_cells -hierarchical -quiet -filter {PRIMITIVE_GROUP == FLOP_LATCH && NAME =~ u_dut/g_out*.u_out/valid_q_reg*}]]
    rc_say $fh v4_audit_out_sin_ffs $out_sin_ffs
    rc_say $fh v4_audit_out_val_ffs $out_val_ffs

    # 4. Final output registers, BOTH outputs counted separately.  In the RSR
    #    modes RTL the q0 output register is the out-lane register sin_q (the
    #    q0_r name belongs to the TMR-D RTL); q1 is q1_r when HAS_Q1=1.
    #    Dual-output modes (CV/HR/HV) therefore show sin_q + q1_r = 36 + 36 = 72 FFs;
    #    single-output modes (CR/LR/LV) show 36 + 0 = 36.
    set q0_out_ffs 0
    set q1_out_ffs 0
    foreach oc [get_cells -hierarchical -quiet -filter {PRIMITIVE_GROUP == FLOP_LATCH && NAME =~ u_dut/*}] {
        set ocn [format %s $oc]
        if {[string match "*sin_q_reg*" $ocn] || [string match "*q0_r_reg*" $ocn]} { incr q0_out_ffs }
        if {[string match "*q1_r_reg*" $ocn]} { incr q1_out_ffs }
    }
    rc_say $fh v4_audit_out_q0_r_ffs $q0_out_ffs
    rc_say $fh v4_audit_out_q1_r_ffs $q1_out_ffs
    rc_say $fh v4_audit_out_total_ffs [expr {$q0_out_ffs + $q1_out_ffs}]

    # ---- foreign & interface PIP isolation (unchanged accounting) ----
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

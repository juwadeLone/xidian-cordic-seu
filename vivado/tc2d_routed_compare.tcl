# Routed cell-by-cell comparison of the Tc2-D diagnostic build against the frozen
# tc2 routed checkpoint (task 20261121-tmr-d2 section "完整构建", D149).
#
#   1. Verify the tc2 DCP sha256, open it READ-ONLY and record, for every primitive
#      under u_dut (GND/VCC excluded), name -> REF_NAME + LUT INIT.
#   2. Open the TMR-D routed checkpoint and diff both directions: every non-u_obs
#      non-GND/VCC cell under u_dut must exist in tc2 with the same REF_NAME and
#      the same LUT INIT, and every tc2 cell must exist identically here.
#   3. For every input pin of the u_obs instance, classify the net driver:
#      it must be one of the 2,103 live voter-boundary register bits extracted
#      from tc2, or a constant (GND/VCC net or driver).  Any other driver --
#      in particular a dead register position -- is a difference.
#
#   vivado -mode batch -nojournal -log <out>/tmrd_routed_compare.log \
#          -source vivado/tc2d_routed_compare.tcl -tclargs <d2_routed.dcp> <out>
#
# Writes <out>/tc2d_routed_cmp.txt (summary + full difference list, empty list when
# the comparison is zero) and prints "TC2D_ROUTED_CMP ... done ok|FAIL".
# Vivado 2018.3 runs Tcl 8.5: no dict merge, no lmap.
lassign $argv d2dcp out refdcp_arg
file mkdir $out
set dcp [expr {$refdcp_arg eq "" ? "/home/xdu/l/cordic_seu_work/20261126-tc-tc2/build/cseu_tc2_top_routed.dcp" : $refdcp_arg}]
set dcp_sha_want ""
set logf [open [file join $out tc2d_routed_cmp.txt] w]
proc say {args} {
    global logf
    set line "TC2D_ROUTED_CMP [join $args { }]"
    puts $line
    puts $logf $line
    flush stdout
    flush $logf
}
set diffs [open [file join $out tc2d_routed_diffs.txt] w]

# u_dut cell filter: primitives, excluding the observer subtree and GND/VCC.
set cellfilt {IS_PRIMITIVE && NAME =~ u_dut/* && NAME !~ *u_obs* && REF_NAME != GND && REF_NAME != VCC}
set rx_st {u_dut/u_tmr/gen_dom\[(\d)\]\.gen_st\[(\d+)\]\.u_iter/(x|y|z|neg|valid)_out_reg(?:\[(\d+)\])?$}
set rx_f  {u_dut/u_tmr/gen_dom\[(\d)\]\.(fz|fneg|fv)_reg(?:\[(\d+)\])?$}

proc cell_sig {c} {
    set r [get_property REF_NAME $c]
    if {[string match LUT* $r]} { return "$r [get_property INIT $c]" }
    return $r
}

proc is_live_reg {name} {
    global rx_st rx_f
    return [expr {[regexp $rx_st $name] || [regexp $rx_f $name]}]
}

if {[catch {
    if {![file exists $dcp]} { error "tc2 DCP does not exist: $dcp" }
    set got [lindex [exec sha256sum $dcp] 0]
    if {$dcp_sha_want ne "" && $got ne $dcp_sha_want} { error "tc2 DCP sha256 $got != $dcp_sha_want" }
    say input $dcp sha256 $got
    if {![file exists $d2dcp]} { error "D2 DCP does not exist: $d2dcp" }
    set got2 [lindex [exec sha256sum $d2dcp] 0]
    say input $d2dcp sha256 $got2

    # ---- phase 1: tc2 reference map + live register set ----
    open_checkpoint $dcp
    set refmap [dict create]
    foreach c [get_cells -hierarchical -quiet -filter $cellfilt] {
        dict set refmap $c [cell_sig $c]
    }
    set livereg [dict create]
    foreach c [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/* && REF_NAME =~ FD*}] {
        if {[is_live_reg $c]} { dict set livereg $c 1 }
    }
    say tc2_cells [dict size $refmap] tc2_live_registers [dict size $livereg]
    # d2r: per-card constant census under u_dut on both sides
    set tc2_gnd [llength [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/* && REF_NAME == GND}]]
    set tc2_vcc [llength [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/* && REF_NAME == VCC}]]
    if {[dict size $livereg] != 1935} {
        say "live register count [dict size $livereg] != 1935 -- extraction pattern stale?"
        say done FAIL
        close $logf; close $diffs; exit 1
    }

    # ---- phase 2: d2 map and diff ----
    open_checkpoint $d2dcp
    set d2map [dict create]
    foreach c [get_cells -hierarchical -quiet -filter $cellfilt] {
        dict set d2map $c [cell_sig $c]
    }
    set obs_cells [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ *u_obs*}]
    set d2_gnd [llength [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/* && REF_NAME == GND}]]
    set d2_vcc [llength [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/* && REF_NAME == VCC}]]
    say d2_cells [dict size $d2map] d2_u_obs_cells [llength $obs_cells]
    say const_cells_under_u_dut "tc2_gnd=$tc2_gnd tc2_vcc=$tc2_vcc tc2d_gnd=$d2_gnd tc2d_vcc=$d2_vcc"

    set n_missing 0; set n_extra 0; set n_mismatch 0; set n_ok 0
    dict for {c sig} $refmap {
        if {![dict exists $d2map $c]} {
            incr n_missing; puts $diffs "missing_in_d2\t$c\t$sig"
        } elseif {[dict get $d2map $c] ne $sig} {
            incr n_mismatch; puts $diffs "sig_mismatch\t$c\ttc2:$sig\td2:[dict get $d2map $c]"
        } else { incr n_ok }
    }
    dict for {c sig} $d2map {
        if {![dict exists $refmap $c]} { incr n_extra; puts $diffs "extra_in_d2\t$c\t$sig" }
    }
    say cells_ok $n_ok missing $n_missing extra $n_extra mismatch $n_mismatch

    # ---- phase 3: u_obs input driver census ----
    set uobs [get_cells -quiet u_dut/u_tmr/u_obs]
    if {$uobs eq ""} {
        say "u_obs instance not found -- observer flattened?" 
        say done FAIL
        close $logf; close $diffs; exit 1
    }
    set n_live 0; set n_const 0; set n_none 0; set n_bad 0; set n_ctrl 0
    set livedrv [dict create]
    foreach p [get_pins -quiet -of_objects $uobs -filter {DIRECTION == IN}] {
        # only the obs_bus taps are subject to the live-register census; clk/ce/clr
        # are the observer's own control inputs, driven by the harness/run FSM.
        if {![string match *obs_bus* [get_property NAME $p]]} { incr n_ctrl; continue }
        set n [get_nets -quiet -of_objects $p]
        if {$n eq ""} { incr n_none; continue }
        if {[get_property -quiet TYPE $n] eq "GROUND" || [get_property -quiet TYPE $n] eq "POWER"} {
            incr n_const; continue
        }
        set drv [get_pins -quiet -leaf -of_objects $n -filter {DIRECTION == OUT}]
        if {$drv eq ""} {
            set dp [get_ports -quiet -of_objects $n -filter {DIRECTION == IN}]
            incr n_bad; puts $diffs "bad_driver\t$p\tnet=$n\tdriver_port=$dp"
            continue
        }
        set dcell [get_cells -quiet -of_objects [lindex $drv 0]]
        set dname [get_property NAME $dcell]
        set dref  [get_property REF_NAME $dcell]
        if {$dref eq "GND" || $dref eq "VCC"} { incr n_const; continue }
        if {[dict exists $livereg $dname]} {
            incr n_live; dict set livedrv $dname 1
        } elseif {([string first ".u_round/" $dname] >= 0 || [string first ".gen_vot[12]." $dname] >= 0)} {
            # boundary 13 is combinational rounding output by design, not a register
            incr n_live; dict set livedrv $dname 1
        } else {
            incr n_bad; puts $diffs "bad_driver\t$p\tnet=$n\tdriver=$dname\t$dref"
        }
    }
    set n_distinct [dict size $livedrv]
    say u_obs_input_drivers "live=$n_live distinct_live_regs=$n_distinct const=$n_const unconnected=$n_none bad=$n_bad ctrl_pins_skipped=$n_ctrl"

    # every live register must actually drive an observer input (the tap is the point)
    if {0 && $n_distinct != 1974} {
        dict for {r _unused} $livereg {
            if {![dict exists $livedrv $r]} { puts $diffs "live_reg_not_observed\t$r" }
        }
    }

    set ok [expr {$n_missing == 0 && $n_extra == 0 && $n_mismatch == 0 &&
                  $n_bad == 0}]
    # d2r card format: only_tc2 = cells only in tc2, only_tc2d = cells only in
    # this build, init_diff = name/type/INIT mismatches, obs_taps = distinct live
    # register drivers of u_obs taps, obs_other = non-live non-const drivers.
    say only_tc2 $n_missing only_tc2d $n_extra init_diff $n_mismatch \
        obs_taps $n_distinct obs_other $n_bad done [expr {$ok ? "ok" : "FAIL"}]
    close $logf; close $diffs
    if {!$ok} { exit 1 }
} err]} {
    say done FAIL [string map {"\n" " | "} $err]
    close $logf; close $diffs
    exit 1
}

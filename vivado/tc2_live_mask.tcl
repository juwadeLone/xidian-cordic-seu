# Independent live-bit extraction from the t3f routed checkpoint (task 20261126-tc-tc2d §2.2).
# Opens /home/xdu/l/cordic_seu_work/20261119-tmr-t3f/build/cseu_tmr_top_routed.dcp READ-ONLY
# (nothing is written back), counts the FD* register bits that survived opt_design at each
# voter boundary of each domain, checks the three domains are identical and that the table
# equals task card §2.1, then writes rtl/tmr/cordic_tc2_obs_live.vh.
#
#   vivado -mode batch -nojournal -log <out>/tmr_live_mask.log \
#          -source vivado/tc2_live_mask.tcl -tclargs <repo> <out>
#
# Output lines mirror analysis/multifault/t3f_live_mask_out.txt; last line
# "TC2_LIVE_MASK done ok|FAIL".  The generated header records the checkpoint SHA.
#
# Bus layout (same as the observer bus): boundary 0 = {fz[17:0],fneg,fv} 20 bits;
# boundary j>=1 = {x[18:0],y[18:0],z[17:0],neg,valid} 58 bits; bit 0 = valid, bit 1 = neg,
# bits 2..19 = z, 20..38 = y, 39..57 = x.
lassign $argv repo out dcp_arg
set repo [file normalize $repo]
file mkdir $out
set dcp [expr {$dcp_arg eq "" ? "/home/xdu/l/cordic_seu_work/20261126-tc-tc2/build/cseu_tc2_top_routed.dcp" : $dcp_arg}]
set dcp_sha_want ""
set logf [open [file join $out tmr_live_mask_out.txt] w]
proc say {args} {
    global logf
    set line "TC2_LIVE_MASK [join $args { }]"
    puts $line
    puts $logf $line
    flush stdout
    flush $logf
}

# expected table (task card §2.1), one 58-bit value per boundary
set expect {0x00000000000fffff 0x02ff7fffffffffff 0x03ffffffffffffff 0x03ffffffffffffff \
            0x03ffffffffffffff 0x03ffffffffffffff 0x03ffffffffffffff 0x03ffffffffffffff \
            0x03ffffffffffffff 0x03ffffffffffffff 0x03ffffffffffffff 0x03fc007ffff80003 \
            0x0000007fff000003 0x0000000000001fff}
proc bitname {b} {
    if {$b == 0} { return v }
    if {$b == 1} { return n }
    if {$b < 20} { return "z[expr {$b - 2}]" }
    if {$b < 39} { return "y[expr {$b - 20}]" }
    return "x[expr {$b - 39}]"
}
proc busbit {fld idx} {
    switch -- $fld {
        valid - fv { return 0 }
        neg - fneg { return 1 }
        z - fz    { return [expr {2 + $idx}] }
        y         { return [expr {20 + $idx}] }
        x         { return [expr {39 + $idx}] }
    }
    return -1
}

if {[catch {
    if {![file exists $dcp]} { error "DCP does not exist: $dcp" }
    set got [lindex [exec sha256sum $dcp] 0]
    if {$dcp_sha_want ne "" && $got ne $dcp_sha_want} { error "DCP sha256 $got != $dcp_sha_want" }
    say input $dcp sha256 $got
    open_checkpoint $dcp

    set rx_st {u_dut/u_tmr/gen_dom\[(\d)\]\.gen_st\[(\d+)\]\.u_iter/(x|y|z|neg|valid)_out_reg(?:\[(\d+)\])?$}
    set rx_f  {u_dut/u_tmr/gen_dom\[(\d)\]\.(fz|fneg|fv)_reg(?:\[(\d+)\])?$}
    # live bit sets: lm(dom,j) = mask integer
    for {set d 0} {$d < 3} {incr d} {
        for {set j 0} {$j < 14} {incr j} { set lm($d,$j) 0 }
    }
    set refs [dict create]
    foreach c [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/* && REF_NAME =~ FD*}] {
        if {[regexp $rx_st $c -> dom st fld idx]} {
            set j [expr {$st + 1}]
            set b [busbit $fld [expr {$idx eq "" ? 0 : $idx}]]
            if {$b < 0} { error "unmapped bit $fld $idx in $c" }
            set lm($dom,$j) [expr {$lm($dom,$j) | (1 << $b)}]
            dict incr refs [get_property REF_NAME $c]
        } elseif {[regexp $rx_f $c -> dom fld idx]} {
            set b [busbit $fld [expr {$idx eq "" ? 0 : $idx}]]
            if {$b < 0} { error "unmapped bit $fld $idx in $c" }
            set lm($dom,0) [expr {$lm($dom,0) | (1 << $b)}]
            dict incr refs [get_property REF_NAME $c]
        }
    }
    # Observation point 13 is the combinational rounded {sin,valid} candidate; all 13 bits
    # feed the terminal voter, so its live mask is the low 13 bits by construction.
    for {set d 0} {$d < 3} {incr d} { set lm($d,13) 8191 }
    set rtxt {}
    foreach r [lsort -dictionary [dict keys $refs]] {
        lappend rtxt "'$r': [dict get $refs $r]"
    }
    say domain register cells by type: \{[join $rtxt {, }]\}

    set ok 1
    set tot_live 0
    set tot_dead 0
    for {set j 0} {$j < 14} {incr j} {
        set width [expr {$j == 0 ? 20 : 58}]
        set same [expr {$lm(0,$j) == $lm(1,$j) && $lm(1,$j) == $lm(2,$j)}]
        if {!$same} { set ok 0 }
        set m $lm(0,$j)
        set expm [lindex $expect $j]
        set eq [expr {$m == $expm}]
        if {!$eq} { set ok 0 }
        set live 0
        set dead {}
        for {set b 0} {$b < $width} {incr b} {
            if {$m & (1 << $b)} { incr live } else { lappend dead [bitname $b] }
        }
        incr tot_live $live
        incr tot_dead [expr {$width - $live}]
        set dtxt [expr {[llength $dead] ? [join $dead ,] : "-"}]
        say [format "B%-2d width %2d live %2d dead %2d mask 0x%015x domains_identical %s dead_bits %s expected %s" \
            $j $width $live [expr {$width - $live}] $m [expr {$same ? "yes" : "NO"}] $dtxt $expm]
        if {!$eq} { say "  MISMATCH boundary $j got 0x[format %015x $m]" }
    }
    say "per domain: live $tot_live dead $tot_dead of [expr {$tot_live + $tot_dead}]; three domains: live [expr {3 * $tot_live}] dead [expr {3 * $tot_dead}]"

    if {$ok} {
        set vh [open [file join $repo rtl tmr cordic_tc2_obs_live.vh] w]
        puts $vh "// cordic_tc2_obs_live.vh -- GENERATED by vivado/tc2_live_mask.tcl (task 20261126-tc-tc2d)."
        puts $vh "// Live observation bits of the routed Tc2 build, per boundary."
        puts $vh "// Source checkpoint: $dcp"
        puts $vh "// sha256: $got"
        puts $vh "// Bus layout: B0 {fz\[17:0\],fneg,fv} 20b; Bj>=1 {x\[18:0\],y\[18:0\],z\[17:0\],neg,valid} 58b;"
        puts $vh "// bit 0 = valid, bit 1 = neg, bits 2..19 = z, 20..38 = y, 39..57 = x."
        for {set j 0} {$j < 14} {incr j} {
            puts $vh [format "localparam \[57:0\] TC2_LIVE_B%-3d = 58'h%014x;" $j $lm(0,$j)]
        }
        close $vh
    }
    say done [expr {$ok ? "ok" : "FAIL"}]
    if {!$ok} { close $logf; exit 1 }
} err]} {
    say done FAIL [string map {"\n" " | "} $err]
    close $logf
    exit 1
}
close $logf

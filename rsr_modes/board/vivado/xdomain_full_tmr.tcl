# Full-chip TMR cross-domain net audit for the modes-board TMR / TMR-D builds
# (Stage F1).  Standalone on ANY routed checkpoint that contains the partitioned
# three-domain kernel -- the full-board cseu_tmr_modes_top / cseu_tmrd_modes_top
# DCPs AND the 12 out-of-context TT-*/TZ-* DCPs (cordic_tmr_modes_clean top, whose
# kernel instance is also named u_dut).
#
#   vivado -mode batch -nojournal -log <out>/xdomain_full.log \
#          -source vivado/xdomain_full_tmr.tcl \
#          -tclargs <routed.dcp> <out_txt>
#
# Semantics (net level, every net touching u_dut/*):
#   * domain classes a/b/c come from gen_dom[0..2] cell names; u_vot_out -> v,
#     u_obs -> d, g_obs_bus* -> o, other u_dut cells -> s, outside u_dut -> h.
#   * primary ports clk/rst/ce/i_valid/i_x/i_y/i_z and nets carrying non-DUT
#     (h) pins are excluded -- they are the intentional broadcast inputs.
#   * a net whose pins span >= 2 domains is ALLOWED only when it is a voter
#     input net: a single driver that is a domain-local boundary register Q
#     (gen_dom[d].gen_st[k].u_st/q_*_reg*/Q, gen_dom[d].g_r0t.r0c_reg*/Q,
#     gen_dom[d].g_r0*/*_reg*/Q) or a boundary-13 rounding cone output
#     (gen_dom[d].u_round/*), and every load in a DIFFERENT domain d' != d is a
#     voter-scope cell (gen_dom[d'].g_v0*/gen_votm[*]/g_v12*) or an observer tap
#     (u_obs/*, g_obs_bus*).  Loads in the driver's own domain are local fanout.
#   * ANY other net spanning >= 2 domains (control LUTs, shared logic, ...) is a
#     FULL_XDOMAIN_NET.
#
# Prints "FULL_XDOMAIN_NETS <n>" and "FULL_XDOMAIN done ok|FAIL"; the standalone
# mode exits 0 iff n == 0.  Tcl 8.5 (Vivado 2018.3): no dict merge, no lmap.

proc xdom_say {args} { puts "FULL_XDOMAIN [join $args { }]"; flush stdout }

# pin -> domain class letter: a/b/c = gen_dom[0..2], v = u_vot_out, d = u_obs,
# o = g_obs_bus packing, s = other shared u_dut, h = outside u_dut / no cell.
proc xdom_class_of_pin {p root} {
    set c [get_cells -quiet -of_objects $p]
    if {$c eq ""} {
        # port pin of u_dut itself or a top-level port: outside the kernel
        return h
    }
    if {![string match "$root/*" $c] && $c ne $root} { return h }
    if {[regexp {gen_dom\[0\]} $c]} { return a }
    if {[regexp {gen_dom\[1\]} $c]} { return b }
    if {[regexp {gen_dom\[2\]} $c]} { return c }
    if {[regexp {u_vot_out} $c]} { return v }
    if {[string match "*u_obs*" $c]} { return d }
    if {[string match "*g_obs_bus*" $c]} { return o }
    return s
}

# driver cell -> owning domain letter, or "" when the cell is not a legal
# domain-local boundary source.  Legal sources (cell name under <root>):
#   gen_dom[d].gen_st[k].u_st/q_*_reg*   stage boundary register Q
#   gen_dom[d].g_r0t.r0c_reg*           TRIM=1 compressed R[0] register Q
#   gen_dom[d].g_r0*/ *_reg*            TRIM=0 boundary-0 field registers Q
#   gen_dom[d].u_round/*                boundary-13 combinational rounding cone
proc xdom_driver_domain {cell pin root} {
    if {$cell eq ""} { return "" }
    # NB: generate-index brackets make glob matching fragile inside "..." (a
    # bare \[ collapses to '[' and opens a character class), so the prefix and
    # scope checks below use plain string ops / regexp instead.
    set pref "$root/gen_dom\["
    if {[string range $cell 0 [expr {[string length $pref] - 1}]] ne $pref} { return "" }
    set d ""
    if {[regexp {gen_dom\[0\]} $cell]} { set d a } elseif {[regexp {gen_dom\[1\]} $cell]} { set d b } elseif {[regexp {gen_dom\[2\]} $cell]} { set d c }
    if {$d eq ""} { return "" }
    # sequential boundary registers: Q output pin only
    if {[regexp {gen_st\[[0-9]+\]\.u_st/q_[^/]*_reg} $cell] ||
        [regexp {g_r0t\.r0c_reg} $cell] ||
        [regexp {g_r0[^./]*[./].*_reg} $cell]} {
        if {[string match "Q*" $pin]} { return $d }
        return ""
    }
    # boundary-13 rounding cone (combinational, feeds u_vot_out / u_obs taps)
    if {[regexp {\.u_round/} $cell]} { return $d }
    return ""
}

# load pin -> 1 when the load sits in a voter scope of its own domain or in the
# shared observer taps; voter scopes are the only places a foreign-domain
# boundary bit may legitimately be consumed.
proc xdom_voter_load {p root} {
    set c [get_cells -quiet -of_objects $p]
    if {$c eq ""} { return 0 }
    if {![string match "$root/*" $c] && $c ne $root} { return 0 }
    if {[regexp {gen_dom\[[012]\]\.(g_v0|g_v12|gen_vot)} $c]} { return 1 }
    if {[string match "*u_obs*" $c]} { return 1 }
    if {[string match "*g_obs_bus*" $c]} { return 1 }
    if {[regexp {u_vot_out} $c]} { return 1 }
    return 0
}

proc xdom_domain_of_cell {cell} {
    if {[regexp {gen_dom\[0\]} $cell]} { return a }
    if {[regexp {gen_dom\[1\]} $cell]} { return b }
    if {[regexp {gen_dom\[2\]} $cell]} { return c }
    return ""
}

proc xdom_domain_of_pin {p} {
    set c [get_cells -quiet -of_objects $p]
    if {$c eq ""} { return "" }
    return [xdom_domain_of_cell $c]
}

# Audit the currently-open design.  Returns the number of violating nets and
# appends detail lines to <out_txt> (created/truncated here).
proc xdomain_full_tmr_check {out_txt} {
    set fh [open $out_txt w]
    # ---- locate the kernel root: prefix before /gen_dom[0] ----
    # Vivado's NAME =~ treats [] literally (glob-like); do NOT backslash-escape
    # the generate-index brackets or the match silently returns nothing.
    set probe [get_cells -hierarchical -quiet -filter {NAME =~ *gen_dom[0].gen_st[0].u_st*}]
    if {[llength $probe] == 0} {
        puts $fh "FULL_XDOMAIN error no gen_dom[0].gen_st[0].u_st cell found"
        close $fh
        xdom_say error no_kernel_root
        return -1
    }
    set sample [lindex $probe 0]
    set root ""
    if {[regexp {^(.*)/gen_dom\[0\]} $sample -> r]} { set root $r }
    xdom_say root $root probe_cells [llength $probe]

    set n_bad 0
    set n_allowed 0
    set n_skip 0
    # every routed signal net; a net is in scope when >=1 leaf pin belongs to root
    foreach n [get_nets -hierarchical -quiet -filter {TYPE != POWER && TYPE != GROUND && ROUTE_STATUS == ROUTED}] {
        set pins [get_pins -quiet -leaf -of_objects $n]
        if {[llength $pins] == 0} { continue }
        # class set + domain set + in-scope flag
        set classes [dict create]
        set doms [dict create]
        set in_scope 0
        foreach p $pins {
            set g [xdom_class_of_pin $p $root]
            # record EVERY class incl. h: a net touching any pin outside u_dut
            # (broadcast clk/rst/ce/i_*, top-level ports, harness cells) is an
            # intentional interface net and is excluded below.
            dict set classes $g 1
            if {$g eq "h"} { continue }
            set in_scope 1
            if {$g eq "a" || $g eq "b" || $g eq "c"} { dict set doms $g 1 }
        }
        if {!$in_scope} { continue }
        set ndom [dict size $doms]
        if {$ndom < 2} { incr n_skip; continue }
        # broadcast/control ports carry h pins: excluded by design
        if {[dict exists $classes h]} { incr n_skip; continue }
        # ---- candidate violation: verify the allowed voter-input shape ----
        set ndrv 0
        set drv_dom ""
        set drv_cell ""
        set drv_pin ""
        foreach p $pins {
            if {[get_property -quiet DIRECTION $p] eq "OUT" ||
                [get_property -quiet DIRECTION $p] eq "INOUT"} {
                incr ndrv
                set dc [get_cells -quiet -of_objects $p]
                set dp [get_property -quiet NAME $p]
                # leaf pin name is the last /-component
                if {[regexp {/([^/]+)$} $p -> lp]} { set dp $lp }
                set dd [xdom_driver_domain $dc $dp $root]
                if {$dd ne ""} { set drv_dom $dd; set drv_cell $dc; set drv_pin $p }
            }
        }
        set ok 0
        if {$ndrv == 1 && $drv_dom ne ""} {
            set ok 1
            foreach p $pins {
                set d [get_property -quiet DIRECTION $p]
                if {$d eq "OUT" || $d eq "INOUT"} continue
                set ld [xdom_domain_of_pin $p]
                if {$ld eq ""} {
                    # shared-surface load: only observer taps / terminal voter allowed
                    if {![xdom_voter_load $p $root]} { set ok 0 }
                    continue
                }
                # driver's own domain: local fanout is always allowed
                if {$ld eq $drv_dom} continue
                if {![xdom_voter_load $p $root]} { set ok 0 }
            }
        }
        if {$ok} {
            incr n_allowed
            puts $fh "FULL_XDOMAIN allowed\t$n\tdomains=[lsort [dict keys $doms]]\tdriver=$drv_cell/$drv_pin"
        } else {
            incr n_bad
            puts $fh "FULL_XDOMAIN_NET\t$n\tdomains=[lsort [dict keys $doms]]\tdrivers=$ndrv\tdriver_cell=$drv_cell"
            foreach p $pins {
                set d [get_property -quiet DIRECTION $p]
                set c [get_cells -quiet -of_objects $p]
                puts $fh "\tpin\t$p\tdir=$d\tcell=$c\tdom=[xdom_domain_of_pin $p]"
            }
        }
    }
    puts $fh "FULL_XDOMAIN_NETS $n_bad"
    puts $fh "FULL_XDOMAIN allowed_voter_input_nets $n_allowed skipped_nets $n_skip"
    close $fh
    if {$n_bad == 0} {
        xdom_say nets $n_bad allowed $n_allowed done ok
        return 0
    } else {
        xdom_say nets $n_bad allowed $n_allowed done FAIL
        return $n_bad
    }
}

# Standalone entry: -tclargs <routed.dcp> <out_txt>
if {[llength $argv] == 2} {
    set dcp [lindex $argv 0]
    set out_txt [lindex $argv 1]
    if {![file exists $dcp]} { puts "FULL_XDOMAIN error dcp not found: $dcp"; exit 2 }
    open_checkpoint $dcp
    set rc [xdomain_full_tmr_check $out_txt]
    close_design
    puts "FULL_XDOMAIN_NETS [expr {$rc < 0 ? -1 : $rc}]"
    if {$rc == 0} { exit 0 } else { exit 1 }
}

# Per-pip downstream-load analysis of the TMR-HV-D routed checkpoint (modes_board Stage 5).
# Adapted from origin/tmr12-v0:mapping/tc2d_pip_loads.tcl: observer prefix u_dut/u_obs/
# (cordic_tmr_modes_diag is u_dut directly), and self-check 1 (the 1,974-live-register
# enumeration of the tc2 hierarchy) is replaced by the handoff-sanctioned global checks:
# every observer load reached through >=1 observer-only pip (ck3), no observer-only pip
# on a non-observer path (ck4), dangling == 0.  Original header follows.
#
# Original: Per-pip downstream-load analysis of the TMR-D routed checkpoint (task 20261121-tmr-d3 §2.1).
# Opens the d2r routed checkpoint READ-ONLY (nothing is written back).  For every net that
# has at least one observer load or is driven by the observer it walks the routed pip tree
# from the driver node and computes, per pip, the set of leaf loads downstream of it:
#
#   observer load        input pin of a cell under u_dut/u_obs/
#   observer-only pip    all loads downstream of the pip are observer loads
#   observer-driven net  driver cell under u_dut/u_obs/ (all pips count obs-side)
#
#   vivado -mode batch -nojournal -log <out>/tc2d_pip_loads.log \
#          -source mapping/tc2d_pip_loads.tcl -tclargs <dcp> <out_dir> [expected_sha256]
#
# Output <out>/tc2d_pip_loads.tsv:
#   OBSPIP <net> <tile> <src> <dst> only|driven    one row per observer-side pip
#   OBSNET <net> <driver> <obs_loads> <other_loads> <pips> <obs_side_pips> <dangling> <noload>
# Last console line "TC2D_PIP_LOADS nets <n> mixed <n> obs_only_nets <n> obs_driven_nets <n>
# pips_only <n> pips_driven <n> dangling <n> noload <n> done ok|FAIL".
#
# Self-checks (any failure -> FAIL):
#   1. the output nets of the 1,974 live Tc2 observation-boundary registers (naming rules of
#      vivado/tmr_live_mask.tcl) are all present, each with >=1 observer and >=1 other load;
#   2. no dangling pip: every pip is part of the routed tree, i.e. its two endpoints are
#      nodes reachable from the source set (a pip that cannot be placed in the tree -
#      unparseable name, endpoint wire in no node, unreached component - counts dangling).
#      Pips whose downstream subtree carries no leaf load (e.g. global-clock taps
#      GCLK->>CLK_L0 into tiles with no clocked cell) are *not* dangling: they sit on a
#      complete driver->tap route.  They are reported separately as "noload" and are never
#      observer-side (a pip with no observer load downstream can never be obs-specific);
#   3. every observer load is reached through >=1 observer-only pip;
#   4. no observer-only pip sits on a path to a non-observer load.
#
# The routing tree is walked through nodes: a pip connects the node containing its source
# wire to the node containing its destination wire.  Edges are undirected; the orientation
# comes from a DFS seeded at the source set: the driver pin's node (resolved via
# get_nodes -of_objects on the driver site pin) when one exists, else every node with no
# directed pip into it.  The seed set is multi-source on purpose: constant nets have an
# independent GND_WIRE/POWER_WIRE source inside each tile, so a routed const net is a
# forest, not a single tree.  A pip whose endpoints belong to different source trees lies
# between two sources and can never be observer-specific; it is classified "trunk".
# Vivado 2018.3 runs Tcl 8.5: no lmap, no lsort -stride.

lassign $argv dcp out expect_sha
set dcp [file normalize $dcp]
file mkdir $out
set logf [open [file join $out tc2d_pip_loads_out.txt] w]
set tsvf [open [file join $out tc2d_pip_loads.tsv] w]
proc say {args} {
    global logf
    set line "TC2D_PIP_LOADS [join $args { }]"
    puts $line
    puts $logf $line
    flush stdout
    flush $logf
}
proc det {args} {
    global tsvf
    puts $tsvf [join $args "\t"]
}

# site-pin wire prefixes (same table as mapping/census.py SITE_PIN_PREFIX)
proc site_wire {tile spin} {
    # spin like SLICE_X96Y304/B2 -> wire CLBLL_L_X58Y304/CLBLL_LL_B2
    if {![regexp {^SLICE_X(\d+)Y\d+/(\w+)$} $spin -> x pin]} { return "" }
    if {![regexp {^(CLBL[LM])_[LR]_X} $tile -> tk]} { return "" }
    set idx [expr {$x % 2}]
    set pre ""
    if {$tk eq "CLBLL"} {
        set pre [expr {$idx == 0 ? "CLBLL_LL_" : "CLBLL_L_"}]
    } else {
        set pre [expr {$idx == 0 ? "CLBLM_M_" : "CLBLM_L_"}]
    }
    return "$tile/$pre$pin"
}

# pip name -> tile src dst.  census.py PIP_RE uses (->>|->); for graph traversal the
# bidirectional form (<<->>) must be tried first or "LV0<<->>LH12" mis-splits into
# src "LV0<<".  For census bit attribution that mis-split is harmless (dst is still the
# real wire "LH12"); here the real src wire is needed to build the node graph.
proc pip_parts {name} {
    if {![regexp {^([^/]+)/([A-Z0-9_]+)\.(.+?)(<<->>|->>|->)(.+)$} $name -> tile tt src arrow dst]} {
        return {}
    }
    return [list $tile $src $dst]
}

# parent (routed) net name of a node object
proc net_of_node {nd} {
    set nn [get_nets -quiet -of_objects $nd]
    if {![llength $nn]} { return "" }
    set par [get_property PARENT $nn]
    return [expr {$par eq "" ? [get_property NAME $nn] : $par}]
}

# node of a leaf pin: site pin -> node, filtered to this net; falls back to the
# SLICE wire-prefix table when get_nodes returns nothing for the site pin.
proc pin_node {pin netname wnVar} {
    upvar $wnVar wn
    foreach sp [get_site_pins -quiet -of_objects $pin] {
        foreach nd [get_nodes -quiet -of_objects $sp] {
            if {[net_of_node $nd] eq $netname} { return [get_property NAME $nd] }
        }
        set tn [get_property NAME [get_tiles -quiet -of_objects $sp]]
        set wname [site_wire $tn [get_property NAME $sp]]
        if {[dict exists $wn $wname]} { return [dict get $wn $wname] }
    }
    return ""
}

if {[catch {
    if {![file exists $dcp]} { error "DCP does not exist: $dcp" }
    set got [lindex [exec sha256sum $dcp] 0]
    if {$expect_sha ne "" && $got ne $expect_sha} { error "DCP sha256 $got != $expect_sha" }
    say input $dcp sha256 $got
    open_checkpoint $dcp

    set obs_cells [get_cells -hier -quiet -filter {NAME =~ u_dut/u_obs/* && IS_PRIMITIVE}]
    say obs_cells [llength $obs_cells]
    set obs_in [get_pins -quiet -of_objects $obs_cells -filter {DIRECTION == IN}]
    set obs_out [get_pins -quiet -of_objects $obs_cells -filter {DIRECTION == OUT}]
    say obs_pins_in [llength $obs_in] obs_pins_out [llength $obs_out]

    # nets to analyse: parents of every net that an observer pin touches
    set netset [dict create]
    foreach n [get_nets -quiet -of_objects $obs_in] {
        dict set netset [get_property PARENT $n] load
    }
    foreach n [get_nets -quiet -of_objects $obs_out] {
        dict set netset [get_property PARENT $n] drv
    }
    set nets [lsort -dictionary [dict keys $netset]]
    say nets_with_observer_touch [llength $nets]

    # (modes_board: live-register enumeration of the tc2 hierarchy dropped;
    #  coverage is enforced globally by ck3/ck4/dangling below -- handoff Stage 5 spec)

    set ok 1
    set n_mixed 0; set n_only 0; set n_driven 0
    set p_only 0;  set p_driven 0; set p_dangle 0; set p_noload 0
        set ck3_bad 0; set ck4_bad 0

    foreach name $nets {
        set nobj [get_nets -quiet $name]
        if {[llength $nobj] == 0} continue
        set drv_pins [get_pins -quiet -leaf -of_objects $nobj -filter {DIRECTION == OUT}]
        set ld_pins  [get_pins -quiet -leaf -of_objects $nobj -filter {DIRECTION == IN}]
        set drv_cell [expr {[llength $drv_pins] ? [get_property NAME [get_cells -quiet -of_objects [lindex $drv_pins 0]]] : "?"}]
        set driven [expr {$drv_cell ne "?" && [string match "u_dut/u_obs/*" $drv_cell]}]
        set obs_ld [dict create]; set oth_ld [dict create]
        foreach lp $ld_pins {
            if {[string match "u_dut/u_obs/*" $lp]} {
                dict set obs_ld $lp 1
            } else {
                dict set oth_ld $lp 1
            }
        }
        set pips [get_pips -quiet -of_objects $nobj]

        if {$driven} {
            # every pip of an observer-driven net is observer-side
            incr n_driven
            foreach p $pips {
                set pp [pip_parts $p]
                if {![llength $pp]} { lassign [list $p "" ""] tile src dst } else { lassign $pp tile src dst }
                det OBSPIP $name $tile $src $dst driven
                incr p_driven
            }
            det OBSNET $name $drv_cell [dict size $obs_ld] [dict size $oth_ld] [llength $pips] [llength $pips] 0 0
            continue
        }

        # ---- wire -> node map of this net
        set wn [dict create]
        foreach nd [get_nodes -quiet -of_objects $nobj] {
            foreach w [get_wires -quiet -of_objects $nd] {
                dict set wn [get_property NAME $w] [get_property NAME $nd]
            }
        }
        # ---- node graph: undirected pip edges + per-node loads + in-degree for the roots
        set edges [dict create]; set pedge [dict create]; set indeg [dict create]
        set loads_at [dict create]; set lwire_node [dict create]
        foreach lp $ld_pins {
            set node [pin_node $lp $name wn]
            dict set lwire_node $lp $node
            if {$node eq ""} {
                say warn_unmapped_load $lp
            } else {
                dict lappend loads_at $node $lp
            }
        }
        set pipinfo [dict create]; set pends [dict create]
        foreach p $pips {
            set pp [pip_parts $p]
            if {![llength $pp]} { say warn_bad_pip $p; dict set pipinfo $p untraversed; continue }
            lassign $pp tile src dst
            set sw "$tile/$src"; set dw "$tile/$dst"
            set sn [expr {[dict exists $wn $sw] ? [dict get $wn $sw] : ""}]
            set dn [expr {[dict exists $wn $dw] ? [dict get $wn $dw] : ""}]
            dict set pipinfo $p [list $tile $src $dst]
            if {$sn eq "" || $dn eq ""} { say warn_nodeless_pip $p; continue }
            dict set pends $p [list $sn $dn]
            dict lappend edges $sn $dn
            dict lappend edges $dn $sn
            dict set pedge "$sn|$dn" $p
            dict set pedge "$dn|$sn" $p
            if {![regexp {<<->>} $p]} { dict incr indeg $dn }
        }
        # ---- source set: driver pin's node if resolvable, else all zero-indegree nodes
        # (const nets have one GND_WIRE/POWER_WIRE source per tile -> many sources)
        set srcs {}
        foreach dp $drv_pins {
            set nd [pin_node $dp $name wn]
            if {$nd ne ""} { set srcs [list $nd]; break }
        }
        if {![llength $srcs]} {
            dict for {nd _x} $edges {
                if {![dict exists $indeg $nd]} { lappend srcs $nd }
            }
        }
        if {![llength $srcs]} {
            dict for {nd _x} $edges { lappend srcs $nd; break }
        }
        # ---- DFS from every source; record order, source id, parent node and parent pip
        set order {}; set parent [dict create]; set pnode [dict create]
        set seen [dict create]; set srcid [dict create]
        set stack $srcs
        foreach s $srcs { dict set seen $s 1; dict set srcid $s $s }
        while {[llength $stack]} {
            set stack [lassign $stack cur]
            lappend order $cur
            if {![dict exists $edges $cur]} continue
            foreach nb [dict get $edges $cur] {
                if {[dict exists $seen $nb]} continue
                dict set seen $nb 1
                dict set srcid $nb [dict get $srcid $cur]
                dict set parent $nb [dict get $pedge "$cur|$nb"]
                dict set pnode $nb $cur
                lappend stack $nb
            }
        }
        # ---- downstream loads per node (post-order)
        set down [dict create]
        for {set i [expr {[llength $order] - 1}]} {$i >= 0} {incr i -1} {
            set nd [lindex $order $i]
            set d [dict create]
            if {[dict exists $loads_at $nd]} {
                foreach lp [dict get $loads_at $nd] { dict set d $lp 1 }
            }
            if {![dict exists $edges $nd]} { dict set down $nd $d; continue }
            foreach nb [dict get $edges $nd] {
                if {![dict exists $pnode $nb] || [dict get $pnode $nb] ne $nd} continue
                if {![dict exists $down $nb]} continue
                dict for {lp _v} [dict get $down $nb] { dict set d $lp 1 }
            }
            dict set down $nd $d
        }
        # ---- classify each pip by its child-side downstream set
        set nobs_pip 0; set ndangle 0; set nnoload 0; set pflag [dict create]
        foreach p $pips {
            if {![dict exists $pends $p]} { incr ndangle; incr p_dangle; continue }
            lassign [dict get $pends $p] sn dn
            set child ""
            if {[dict exists $pnode $dn] && [dict get $pnode $dn] eq $sn && [dict get $parent $dn] eq $p} { set child $dn }
            if {[dict exists $pnode $sn] && [dict get $pnode $sn] eq $dn && [dict get $parent $sn] eq $p} { set child $sn }
            if {$child eq ""} {
                if {[dict exists $srcid $sn] && [dict exists $srcid $dn] && \
                    [dict get $srcid $sn] ne [dict get $srcid $dn]} {
                    # edge between two source trees (multi-source const net): never obs-side
                    dict set pflag $p "trunk"
                    continue
                }
                # parallel pip on a node pair already linked by a tree edge: same partition
                if {[dict exists $pnode $dn] && [dict get $pnode $dn] eq $sn} { set child $dn }
                if {[dict exists $pnode $sn] && [dict get $pnode $sn] eq $dn} { set child $sn }
                if {$child eq ""} { incr ndangle; incr p_dangle; continue }
            }
            set d [dict get $down $child]
            set n_obs 0; set n_oth 0
            dict for {lp _v} $d {
                if {[dict exists $obs_ld $lp]} { incr n_obs } else { incr n_oth }
            }
            if {[dict size $d] == 0} {
                # routed branch with no leaf load (unloaded clock taps etc.): on a complete
                # driver->tap path, not dangling; never observer-side either.
                incr nnoload; incr p_noload
                dict set pflag $p "trunk"
                continue
            }
            if {$n_oth == 0} {
                lassign [dict get $pipinfo $p] tile src dst
                det OBSPIP $name $tile $src $dst only
                incr nobs_pip; incr p_only
                dict set pflag $p "only"
            } else {
                dict set pflag $p "trunk"
            }
        }
        det OBSNET $name $drv_cell [dict size $obs_ld] [dict size $oth_ld] [llength $pips] $nobs_pip $ndangle $nnoload
        if {[dict size $obs_ld] && [dict size $oth_ld]} { incr n_mixed }
        if {[dict size $obs_ld] && ![dict size $oth_ld]} { incr n_only }
        if {$ndangle} { set ok 0 }
        # ---- per-load path checks (3 and 4): walk the parent chain up to the root
        dict for {lp node} $lwire_node {
            if {$node eq ""} continue
            set path_has_only 0
            set cur $node
            while {[dict exists $pnode $cur]} {
                set pe [dict get $parent $cur]
                if {[dict exists $pflag $pe] && [dict get $pflag $pe] eq "only"} { set path_has_only 1 }
                set cur [dict get $pnode $cur]
            }
            if {[dict exists $obs_ld $lp]} {
                if {!$path_has_only} { incr ck3_bad; say ck3_no_only_pip_on_path $lp }
            } else {
                if {$path_has_only} { incr ck4_bad; say ck4_only_pip_on_other_path $lp }
            }
        }
    }

    if {$ck3_bad || $ck4_bad} { set ok 0 }

    say ck3 obs_loads_without_only_pip $ck3_bad
    say ck4 other_loads_with_only_pip $ck4_bad
    say nets [llength $nets] mixed $n_mixed obs_only_nets $n_only obs_driven_nets $n_driven \
        pips_only $p_only pips_driven $p_driven dangling $p_dangle noload $p_noload done [expr {$ok ? "ok" : "FAIL"}]
    if {!$ok} { close $logf; close $tsvf; exit 1 }
} err]} {
    say done FAIL [string map {"\n" " | "} $err]
    close $logf
    close $tsvf
    exit 1
}
close $logf
close $tsvf

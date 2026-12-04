# Post-synthesis constraints of the TMR-D diagnostic build (task 20261121-tmr-d1).
# Copy of vivado/cseu_impl_tmr.tcl plus the observer pblock assignment.  Sourced by
# build_cseu_tmrd.tcl after synth_design and before opt_design, because they name
# post-synthesis cells.  Prints "BUILD impl <key> <value>" lines; any missing object
# is an error.
#
# 1. TMR pblocks (ranges were created in vivado/cseu_tmrd_top.xdc; cells are assigned
#    here because generate scopes do not exist before elaboration):
#      pb_dut_a  u_dut/*gen_dom[0]*                    -> CLOCKREGION_X0Y0
#      pb_dut_b  u_dut/*gen_dom[1]*                    -> CLOCKREGION_X0Y1
#      pb_dut_c  u_dut/*gen_dom[2]*                    -> CLOCKREGION_X0Y5
#      pb_tmr_vot u_dut/*gen_vot* + every other u_dut cell not under gen_dom and not
#                under u_obs (voters, fold distribution, output aggregation) -> X0Y6
#      pb_tmr_diag u_dut/u_tmr/u_obs                  -> CLOCKREGION_X1Y6 (TMR-D)
#    All four get CONTAIN_ROUTING (EXCLUDE_PLACEMENT was set in the XDC): nets inside
#    one region cannot leak into another region's frame columns; the voter boundary
#    nets legitimately span regions and are counted separately by region_check_tmr.tcl.
# 2. Harness pblock pb_harness = non-DUT fabric cells in CLOCKREGION_X0Y2:X1Y4 with
#    CONTAIN_ROUTING -- rows 5-6 column X0 are the TMR regions, so the V2 range
#    X0Y2:X1Y6 is narrowed (spec §2.2).  Clock buffers, IO buffers and the
#    PRIMITIVE_GROUP OTHERS cells stay out, as in cseu_impl.tcl.
# 3. Nested pblock pb_uart for u_harness/u_rx|u_tx at the left edge of row 2 (D017).
# 4. Ethernet MMCM at MMCME2_ADV_X0Y3; clock-domain crossings sysclk <-> 125 MHz
#    set_max_delay -datapath_only 8 ns (D016).
proc impl_say {args} { puts "BUILD impl [join $args { }]"; flush stdout }

# ---- 1. TMR domain / voter / observer pblocks ----
set la {} ; set lb {} ; set lc {} ; set lv {} ; set ld {}
foreach c [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_dut/*}] {
    if {[regexp {gen_dom\[0\]} $c]} {
        lappend la $c
    } elseif {[regexp {gen_dom\[1\]} $c]} {
        lappend lb $c
    } elseif {[regexp {gen_dom\[2\]} $c]} {
        lappend lc $c
    } elseif {[regexp {u_obs} $c]} {
        lappend ld $c
    } else {
        # gen_vot* and shared u_dut cells (comment on its own line: Tcl has no
        # end-of-line comments, an inline '#' becomes extra lappend arguments)
        lappend lv $c
    }
}
set dsel [dict create a $la b $lb c $lc v $lv d $ld]
foreach {k pb} {a pb_dut_a b pb_dut_b c pb_dut_c v pb_tmr_vot d pb_tmr_diag} {
    set cells [dict get $dsel $k]
    if {[llength $cells] == 0} { error "impl: no $k cells under u_dut" }
    add_cells_to_pblock [get_pblocks $pb] $cells
    set_property CONTAIN_ROUTING true [get_pblocks $pb]
    impl_say $pb cells [llength $cells]
}

# ---- 2. harness pblock (rows 2-4, both clock columns; rows 5-6 X0 are TMR, X1Y6 is
# pb_tmr_diag -- outside this range, and u_obs sits under u_dut anyway) ----
set all [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && PRIMITIVE_LEVEL != INTERNAL && NAME !~ u_dut/*}]
set inc {}
set exc [dict create]
foreach c $all {
    set g [get_property PRIMITIVE_GROUP $c]
    if {$g in {IO CLK OTHERS}} { dict incr exc "$g:[get_property REF_NAME $c]"; continue }
    lappend inc $c
}
if {[llength $inc] == 0} { error "impl: no harness cells found" }
create_pblock pb_harness
add_cells_to_pblock [get_pblocks pb_harness] $inc
resize_pblock [get_pblocks pb_harness] -add {CLOCKREGION_X0Y2:CLOCKREGION_X1Y4}
set_property CONTAIN_ROUTING true [get_pblocks pb_harness]
set grp [dict create]
foreach c $inc { dict incr grp [get_property PRIMITIVE_GROUP $c] }
impl_say pb_harness_cells [llength $inc]
impl_say pb_harness_groups [dict get $grp]
impl_say pb_harness_left_out [dict get $exc]
impl_say pb_harness_range [get_property GRID_RANGES [get_pblocks pb_harness]]

# ---- 3. UART next to its pins (D017, unchanged) ----
set uc [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && PRIMITIVE_LEVEL != INTERNAL && (NAME =~ u_harness/u_rx/* || NAME =~ u_harness/u_tx/*) && PRIMITIVE_GROUP != OTHERS}]
if {[llength $uc] == 0} { error "impl: no UART cells found under u_harness/u_rx, u_harness/u_tx" }
create_pblock pb_uart
add_cells_to_pblock [get_pblocks pb_uart] $uc
resize_pblock [get_pblocks pb_uart] -add {SLICE_X0Y100:SLICE_X5Y119}
set_property PARENT pb_harness [get_pblocks pb_uart]
impl_say pb_uart_cells [llength $uc]
impl_say pb_uart_range [get_property GRID_RANGES [get_pblocks pb_uart]] parent [get_property PARENT [get_pblocks pb_uart]]

# ---- 3b. UART TX output register pinned at SLICE_X1Y100/BFF (D069, unchanged) ----
set ucell [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && NAME =~ u_harness/u_tx/tx_reg}]
if {[llength $ucell] != 1} { error "impl: uart tx_reg not found ([llength $ucell])" }
set_property LOC SLICE_X1Y100 $ucell
set_property BEL BFF $ucell
set_property IS_LOC_FIXED 1 $ucell
set_property IS_BEL_FIXED 1 $ucell
impl_say uart_tx_ff $ucell SLICE_X1Y100/BFF fixed

# ---- 4. Ethernet MMCM placement ----
set mm [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && REF_NAME =~ MMCME2_ADV}]
if {[llength $mm] != 1} { error "impl: expected one MMCME2_ADV, found [llength $mm]: $mm" }
set_property LOC MMCME2_ADV_X0Y3 $mm
impl_say mmcm $mm MMCME2_ADV_X0Y3

# ---- 5. clock-domain crossings ----
set c100 [get_clocks -quiet sysclk]
set c125 [get_clocks -quiet -of_objects [get_pins -quiet u_eth_clk/u_c0/O]]
if {[llength $c100] != 1 || [llength $c125] != 1} { error "impl: clocks not found (sysclk '$c100', 125 MHz '$c125')" }
set_max_delay -datapath_only -from $c100 -to $c125 8.000
set_max_delay -datapath_only -from $c125 -to $c100 8.000
impl_say cdc_max_delay "$c100 <-> $c125 8.000 ns datapath_only"

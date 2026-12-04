# Post-synthesis constraints of the CORDIC SEU build (D016).  Sourced by build_cseu.tcl after
# synth_design and before opt_design, because they name post-synthesis cells and clocks.
# Prints "BUILD impl <key> <value>" lines; any missing object is an error (the build stops).
#
# 1. Harness pblock (plan V2 §2.3, restored by D016 after D015).  Every non-DUT fabric cell goes into
#    pb_harness = clock regions X0Y2..X1Y6 with CONTAIN_ROUTING, so that nets with no DUT pin are
#    routed inside rows 2..6 and never through the DUT frame columns of X0Y1.  Clock buffers, IO
#    buffers and the PRIMITIVE_GROUP OTHERS cells (VCC/GND and the configuration primitives ICAP,
#    FRAME_ECC, DNA_PORT, USR_ACCESS: fixed sites) are left out.  Rows 2..6 hold 305 RAMB36 and
#    35,550 slices; the ICAP, FRAME_ECC, DNA_PORT and USR_ACCESS sites are in X0Y2, the RGMII bank 15
#    in X0Y3.  The UART pins (IOB_X0Y97/98) and sysclk (IOB_X1Y76, bank 33) stay in row 1; their nets
#    are not contained and are reported by the region check like any other.
# 2. The Ethernet MMCM is placed at MMCME2_ADV_X0Y3, next to the RGMII bank, so that it is not in X0Y1.
# 3. Clock-domain crossings sysclk <-> 125 MHz: set_max_delay -datapath_only 8 ns (one 125 MHz period)
#    in both directions.  The crossings are the start / done toggles (2-flop synchronisers), the
#    quasi-static parameter and result buses (read only while held, see cseu_cmd / cseu_udp_tx) and
#    the rst125 synchroniser.  This replaces the blanket false paths of task 20261109-lab-udp1.
proc impl_say {args} { puts "BUILD impl [join $args { }]"; flush stdout }

# ---- 1. harness pblock ----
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
resize_pblock [get_pblocks pb_harness] -add {CLOCKREGION_X0Y2:CLOCKREGION_X1Y6}
set_property CONTAIN_ROUTING true [get_pblocks pb_harness]
set grp [dict create]
foreach c $inc { dict incr grp [get_property PRIMITIVE_GROUP $c] }
impl_say pb_harness_cells [llength $inc]
impl_say pb_harness_groups [dict get $grp]
impl_say pb_harness_left_out [dict get $exc]
impl_say pb_harness_range [get_property GRID_RANGES [get_pblocks pb_harness]]

# ---- 1b. UART next to its pins (D017) ----
# The UART pins are in row 1 at the left edge (IOB_X0Y97 rx, IOB_X0Y98 tx).  In build 20261109-lab-build2
# the placer put u_rx / u_tx near X30 of row 2, so both pin nets ran along Y97/Y98 through the DUT frame
# columns (8 PIPs).  A nested pblock at the left edge of row 2, right above the pins, keeps the pin-to-
# logic routes a few tiles long, in columns left of the DUT.  Its parent is pb_harness, so the cells stay
# in the contained harness.
set uc [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && PRIMITIVE_LEVEL != INTERNAL && (NAME =~ u_harness/u_rx/* || NAME =~ u_harness/u_tx/*) && PRIMITIVE_GROUP != OTHERS}]
if {[llength $uc] == 0} { error "impl: no UART cells found under u_harness/u_rx, u_harness/u_tx" }
create_pblock pb_uart
add_cells_to_pblock [get_pblocks pb_uart] $uc
resize_pblock [get_pblocks pb_uart] -add {SLICE_X0Y100:SLICE_X5Y119}
set_property PARENT pb_harness [get_pblocks pb_uart]
impl_say pb_uart_cells [llength $uc]
impl_say pb_uart_range [get_property GRID_RANGES [get_pblocks pb_uart]] parent [get_property PARENT [get_pblocks pb_uart]]

# ---- 1c. pin the UART TX output FF (D069) ----
# pb_uart alone was not enough: G6/G6R/G6R2 all placed tx_reg legally, yet the router took
# WW2BEG0 in INT_L_X4Y98 / INT_L_X2Y98 and put the only foreign net into DUT columns.  With the FF
# at SLICE_X1Y100/BFF the shortest path to the IOB runs BQ -> LOGIC_OUTS_L1 (CLBLL_L_X2Y100) ->
# SW2BEG1 (INT_L_X2Y100, clock region X0Y2) -> INT_R_X1Y99 -> IMUX_L34 (INT_L_X0Y98) -> LIOI3: none
# of those tiles is in a DUT frame column (X1/X0 columns hold no DUT cells; Y100 is outside X0Y1).
set tc [get_cells -quiet -hierarchical -filter {NAME =~ u_harness/u_tx/tx_reg}]
if {[llength $tc] != 1} { error "impl: expected one u_harness/u_tx/tx_reg, found [llength $tc]: $tc" }
set_property LOC SLICE_X1Y100 $tc
set_property BEL BFF $tc
set_property IS_LOC_FIXED 1 $tc
set_property IS_BEL_FIXED 1 $tc
impl_say uart_tx_ff "$tc SLICE_X1Y100/BFF fixed"

# ---- 2. Ethernet MMCM placement ----
set mm [get_cells -hierarchical -quiet -filter {IS_PRIMITIVE && REF_NAME =~ MMCME2_ADV}]
if {[llength $mm] != 1} { error "impl: expected one MMCME2_ADV, found [llength $mm]: $mm" }
set_property LOC MMCME2_ADV_X0Y3 $mm
impl_say mmcm $mm MMCME2_ADV_X0Y3

# ---- 3. clock-domain crossings ----
set c100 [get_clocks -quiet sysclk]
set c125 [get_clocks -quiet -of_objects [get_pins -quiet u_eth_clk/u_c0/O]]
if {[llength $c100] != 1 || [llength $c125] != 1} { error "impl: clocks not found (sysclk '$c100', 125 MHz '$c125')" }
set_max_delay -datapath_only -from $c100 -to $c125 8.000
set_max_delay -datapath_only -from $c125 -to $c100 8.000
impl_say cdc_max_delay "$c100 <-> $c125 8.000 ns datapath_only"

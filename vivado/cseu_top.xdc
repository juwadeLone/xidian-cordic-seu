# Board constraints of the CORDIC SEU build (frozen spec D008: one 100 MHz clock).
# Pins and IO standards are those of the taes K7 board (chain/vivado/constraints/k7_udp_ddr.xdc of the
# taes release, builds/W17/source): sysclk AD12 SSTL135 100 MHz; UART TX Y26 / RX AA26 LVCMOS18.

create_clock -period 10.000 -name sysclk [get_ports sysclk]
set_property PACKAGE_PIN AD12 [get_ports sysclk]
set_property IOSTANDARD SSTL135 [get_ports sysclk]

set_property PACKAGE_PIN Y26 [get_ports uart_tx_o]
set_property PACKAGE_PIN AA26 [get_ports uart_rx_i]
set_property IOSTANDARD LVCMOS18 [get_ports {uart_tx_o uart_rx_i}]
# the UART lines are asynchronous to sysclk (2-flop synchroniser in uart_rx)
set_false_path -from [get_ports uart_rx_i]
set_false_path -to [get_ports uart_tx_o]

set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
# Stage 0 offline check §1.3: no POST_CRC, GLUTMASK left at its default (on).
# USR_ACCESS is set by vivado/build_cseu.tcl from its argument.

# ---- placement regions (plan V2 §2.3; stage 0 offline check §2.4) ----
# DUT alone in clock region X0Y1 (all 40 CLB columns board-measured, no dead points, no merged column).
create_pblock pb_dut
add_cells_to_pblock [get_pblocks pb_dut] [get_cells u_dut]
resize_pblock [get_pblocks pb_dut] -add {CLOCKREGION_X0Y1:CLOCKREGION_X0Y1}
set_property CONTAIN_ROUTING true [get_pblocks pb_dut]
set_property EXCLUDE_PLACEMENT true [get_pblocks pb_dut]

# D009 left the harness unconstrained; task 20261109-lab-udp1 then found 158 harness PIPs routed
# through DUT frame columns (D015).  D016 restores the harness pblock of plan V2 §2.3: every non-DUT
# fabric cell goes into pb_harness = clock regions X0Y2..X1Y6 with CONTAIN_ROUTING, defined in
# vivado/cseu_impl.tcl after synthesis.  The post-route check (vivado/region_check.tcl) verifies
# that no non-DUT net routes through a DUT frame column.

# ---- UDP read-back (task 20261109-lab-udp1 §2) ----
# RGMII TX pins and IO standards copied from the taes k7_udp_ddr.xdc (the same board);
# the design is send-only, so there are no RX pins and no IDELAY.
set_property PACKAGE_PIN L23 [get_ports rgmii_txc]
set_property PACKAGE_PIN K25 [get_ports rgmii_tx_ctl]
set_property PACKAGE_PIN M22 [get_ports {rgmii_txd[0]}]
set_property PACKAGE_PIN M23 [get_ports {rgmii_txd[1]}]
set_property PACKAGE_PIN N21 [get_ports {rgmii_txd[2]}]
set_property PACKAGE_PIN N22 [get_ports {rgmii_txd[3]}]
set_property IOSTANDARD LVCMOS33 [get_ports {rgmii_txc rgmii_tx_ctl rgmii_txd[*]}]
set_property SLEW FAST [get_ports {rgmii_txc rgmii_tx_ctl rgmii_txd[*]}]
set_property PACKAGE_PIN W21 [get_ports phy_rst_a_o]
set_property PACKAGE_PIN T20 [get_ports phy_rst_b_o]
set_property IOSTANDARD LVCMOS33 [get_ports {phy_rst_a_o phy_rst_b_o}]

# Clock-domain crossings (100 MHz sysclk <-> 125 MHz Ethernet) and the harness pblock are
# constrained in vivado/cseu_impl.tcl, sourced by build_cseu.tcl after synth_design: they name
# post-synthesis cells and clocks (D016).  The earlier blanket set_false_path between u_cmd and
# u_udp_tx and the rst125_s false path (which matched no object) are replaced there by
# set_max_delay -datapath_only.

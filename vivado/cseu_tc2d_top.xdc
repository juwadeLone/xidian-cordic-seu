# Board constraints of the TMR-D diagnostic build (task 20261121-tmr-d1).  Copy of
# vivado/cseu_tmr_top.xdc plus the observer pblock pb_tmr_diag.  Pins and IO standards are
# those of the taes K7 board, identical to the frozen cseu_top.xdc (frozen spec D008: one
# 100 MHz clock).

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
# USR_ACCESS is set by vivado/build_cseu_tmrd.tcl from its argument (c5e3d001).

# ---- placement regions (spec §2.2; the four board-measured clean regions of
# stage-0 offline check §2.4: X0Y0, X0Y1, X0Y5, X0Y6) ----
# The three datapath domains and the voter/distribution/aggregation region are
# disjoint pblocks; cells are assigned after synthesis in vivado/cseu_impl_tmr.tcl
# (generate scopes do not exist before elaboration).  EXCLUDE_PLACEMENT keeps every
# non-member cell out of these regions; CONTAIN_ROUTING is set there as well.
create_pblock pb_dut_a
resize_pblock [get_pblocks pb_dut_a] -add {CLOCKREGION_X0Y0:CLOCKREGION_X0Y0}
set_property EXCLUDE_PLACEMENT true [get_pblocks pb_dut_a]
create_pblock pb_dut_b
resize_pblock [get_pblocks pb_dut_b] -add {CLOCKREGION_X0Y1:CLOCKREGION_X0Y1}
set_property EXCLUDE_PLACEMENT true [get_pblocks pb_dut_b]
create_pblock pb_dut_c
resize_pblock [get_pblocks pb_dut_c] -add {CLOCKREGION_X0Y5:CLOCKREGION_X0Y5}
set_property EXCLUDE_PLACEMENT true [get_pblocks pb_dut_c]
create_pblock pb_tmr_vot
resize_pblock [get_pblocks pb_tmr_vot] -add {CLOCKREGION_X0Y6:CLOCKREGION_X0Y6}
set_property EXCLUDE_PLACEMENT true [get_pblocks pb_tmr_vot]
# TMR-D observer u_dut/u_tmr/u_obs (task card §2.6): the region right next to pb_tmr_vot.
# xc7k325t has no Y7 row (X0Y6 is the top of the left column), so the closest disjoint
# clock region is X1Y6, same row, one column to the right of the voter region; it is
# outside all four TMR pblocks and outside the harness range X0Y2:X1Y4.
create_pblock pb_tmr_diag
resize_pblock [get_pblocks pb_tmr_diag] -add {CLOCKREGION_X1Y6:CLOCKREGION_X1Y6}
set_property EXCLUDE_PLACEMENT true [get_pblocks pb_tmr_diag]

# The harness pblock (non-DUT cells, CONTAIN_ROUTING) is defined in
# vivado/cseu_impl_tmrd.tcl after synthesis: it must exclude the five DUT regions, so
# its range is X0Y2:X1Y4 (rows 2-4, both clock columns) -- row 6 column X0 belongs to
# pb_tmr_vot, X0Y5 to pb_dut_c, X1Y6 to pb_tmr_diag.  The UART nested pblock, the MMCM
# site and the clock-domain crossings are defined there as in cseu_impl.tcl (D016/D017).

# ---- UDP read-back (same as cseu_top.xdc; send only) ----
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

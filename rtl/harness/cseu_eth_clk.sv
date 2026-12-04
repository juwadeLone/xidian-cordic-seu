`timescale 1ns/1ps
// 125 MHz Ethernet clock pair for the UDP read-back path (task 20261109-lab-udp1 §1).
//
// MMCME2_BASE on the 100 MHz sysclk (BUFG output of cseu_top):
//   CLKFBOUT_MULT_F = 10   -> VCO 1000 MHz (inside the 600..1200 MHz range)
//   CLKOUT0_DIVIDE_F = 8   -> clk125     = 125 MHz, 0 deg   (GMII TX clock)
//   CLKOUT1_DIVIDE_F = 8   -> clk125_90  = 125 MHz, +90 deg (RGMII TXC forwarded
//                                          clock; same convention as the microphase
//                                          clk_wiz "clk125_90" output)
// Both outputs go through BUFGs.  In simulation (CSEU_SIM) there is no MMCM model, so
// the ports alias `clk`; the UDP testbench drives eth_clk itself and never instantiates
// this module's clock outputs.
module cseu_eth_clk (
    input  wire clk,          // 100 MHz sysclk (post-BUFG)
    input  wire rst,
    output wire clk125,
    output wire clk125_90,
    output wire locked
);
`ifdef CSEU_SIM
    assign clk125    = clk;
    assign clk125_90 = clk;
    assign locked    = 1'b1;
`else
    wire clkfb_raw, clkfb_buf;
    wire clkout0, clkout1;

    // MMCME2_BASE parameter set for Vivado 2018.3: fractional divide exists only on
    // CLKOUT0 (_DIVIDE_F); CLKOUT1..6 take integer _DIVIDE; there are no fine-phase
    // adjust or dynamic-reconfiguration ports on the BASE primitive.
    MMCME2_BASE #(
        .BANDWIDTH           ("OPTIMIZED"),
        .CLKFBOUT_MULT_F     (10.000),
        .CLKFBOUT_PHASE      (0.000),
        .CLKIN1_PERIOD       (10.000),
        .CLKOUT0_DIVIDE_F    (8.000),
        .CLKOUT0_PHASE       (0.000),
        .CLKOUT1_DIVIDE      (8),
        .CLKOUT1_PHASE       (90.000),
        .DIVCLK_DIVIDE       (1),
        .REF_JITTER1         (0.010),
        .STARTUP_WAIT        ("FALSE")
    ) u_mmcm (
        .CLKFBIN            (clkfb_buf),
        .CLKFBOUT           (clkfb_raw),
        .CLKIN1             (clk),
        .PWRDWN             (1'b0),
        .RST                (rst),
        .CLKOUT0            (clkout0),
        .CLKOUT1            (clkout1),
        .LOCKED             (locked)
    );

    BUFG u_fb (.I(clkfb_raw), .O(clkfb_buf));
    BUFG u_c0 (.I(clkout0),   .O(clk125));
    BUFG u_c1 (.I(clkout1),   .O(clk125_90));
`endif
endmodule

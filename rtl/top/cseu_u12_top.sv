`timescale 1ns/1ps
// Board top of the unprotected 12-stage baseline (scheme docs/protection_prestudy/12级无防护基线方案_v0.md).
// cseu_top (plan V2 §2.3; frozen spec D008) with only the DUT changed.  Kintex-7 XC7K325T board of the
// taes campaigns: 100 MHz sysclk on AD12 (SSTL135), UART TX Y26 / RX AA26 (LVCMOS18), 115200 8N1
// (vivado/cseu_top.xdc).
//
// UDP read-back (task 20261109-lab-udp1 §1): a second clock domain at 125 MHz from an
// MMCME2_BASE on sysclk feeds the microphase UDP->Ethernet TX chain; output goes out on
// the PHYD RGMII pins (send only).  Pins/io standards follow the taes k7_udp_ddr.xdc.
//
// Hierarchy names are fixed because the pblock, the frame-column checks and the mapping use them:
//   u_dut      the 12-stage DUT (rtl/dut/cordic_sin_u12.sv)        -> pblock pb_dut (the only pblock, D009)
//   u_harness  everything else of the user logic                    -> placer's choice, outside pb_dut
//   u_sem      SEM 4.1 + ICAPE2 + FRAME_ECCE2 (rtl/harness/sem_wrapper.v, taes, unchanged)
// No reset pin: a power-on counter, as in taes (k7_boot.sv).  Reprogramming restarts everything.
module cseu_u12_top #(
    parameter integer BAUD_DIV  = 868,
    parameter integer QUIET_CYC = 200_000,
    parameter         GOLDEN_FILE = "tmr12_expected.hex"
) (
    input  wire sysclk,
    input  wire uart_rx_i,
    output wire uart_tx_o,
    // RGMII TX to PHYD (send only; task card §2)
    output wire       rgmii_txc,
    output wire       rgmii_tx_ctl,
    output wire [3:0] rgmii_txd,
    output wire       phy_rst_a_o,
    output wire       phy_rst_b_o
);
    wire clk;
    BUFG u_bufg (.I(sysclk), .O(clk));

    reg [15:0] por_cnt = 16'd0;
    always @(posedge clk) if (!por_cnt[15]) por_cnt <= por_cnt + 16'd1;
    wire rst = ~por_cnt[15];

    // Ethernet clock pair: 125 MHz GMII + 125 MHz@90 deg RGMII TXC forward
    wire clk125, clk125_90, mmcm_locked;
    cseu_eth_clk u_eth_clk (.clk(clk), .rst(rst), .clk125(clk125), .clk125_90(clk125_90),
                            .locked(mmcm_locked));

    // RGMII TX serializer (microphase, unmodified).  Its rst is the POR level, or-ed with
    // MMCM not-locked (as rst_e in cseu_udp_tx, D016), synchronised into the 125 MHz
    // domain; idelay_clk is unused on the TX side.
    (* ASYNC_REG = "TRUE" *) reg [1:0] rst125_s = 2'b11;
    always @(posedge clk125) rst125_s <= {rst125_s[0], rst | ~mmcm_locked};
    wire rst125 = rst125_s[1];
    wire gmii_tx_dv, gmii_tx_err;
    wire [7:0] gmii_td;
    gmii_to_rgmii u_gmii_rgmii (
        .rst(rst125), .idelay_clk(clk125), .gmii_txc(clk125), .txc_fwd_clk(clk125_90),
        .gmii_tx_dv(gmii_tx_dv), .gmii_tx_err(gmii_tx_err), .gmii_td(gmii_td),
        .rgmii_txc(rgmii_txc), .rgmii_tx_ctl(rgmii_tx_ctl), .rgmii_td(rgmii_txd));

    // PHY reset released when the power-on counter finishes, as in the taes top
    // (phy_rst = por_rst_n there; por_cnt[15] is the same signal here).
    assign phy_rst_a_o = por_cnt[15];
    assign phy_rst_b_o = por_cnt[15];

    wire               dut_rst, dut_ce, dut_valid, dut_o_valid;
    wire [11:0]        dut_phase;
    wire signed [11:0] dut_o_sin;
    cordic_sin_u12 u_dut (.clk(clk), .rst(dut_rst), .ce(dut_ce), .i_valid(dut_valid), .i_phase(dut_phase),
                         .o_valid(dut_o_valid), .o_sin(dut_o_sin));

    wire [7:0] mon_rxdata, mon_txdata;
    wire       mon_rxread, mon_rxempty, mon_txwrite, mon_txfull;
    wire       st_heartbeat, st_init, st_obs, st_corr, st_class, st_inj, st_ess, st_uncorr, st_idle;
    wire       icap_request_unused, icap_grant_unused;
    sem_wrapper u_sem (
        .icap_clk(clk), .icap_resetn(~rst),
        .status_heartbeat(st_heartbeat), .status_initialization(st_init), .status_observation(st_obs),
        .status_correction(st_corr), .status_classification(st_class), .status_injection(st_inj),
        .status_essential(st_ess), .status_uncorrectable(st_uncorr), .status_idle(st_idle),
        .icap_request(icap_request_unused), .icap_grant(icap_grant_unused),
        .monitor_txdata(mon_txdata), .monitor_txwrite(mon_txwrite), .monitor_txfull(mon_txfull),
        .monitor_rxdata(mon_rxdata), .monitor_rxread(mon_rxread), .monitor_rxempty(mon_rxempty));

    (* keep_hierarchy = "yes" *)
    // DUT_LATENCY 14 as cseu_tc2_top; the harness itself is unchanged (its PING reports ITER 13, a constant
    // of cseu_harness, as in cseu_tc2_top; the build is identified by USR_ACCESS)
    cseu_harness #(.BAUD_DIV(BAUD_DIV), .QUIET_CYC(QUIET_CYC), .GOLDEN_FILE(GOLDEN_FILE),
                   .DUT_LATENCY(14)) u_harness (
        .clk(clk), .rst(rst), .uart_rx_i(uart_rx_i), .uart_tx_o(uart_tx_o),
        .dut_rst(dut_rst), .dut_ce(dut_ce), .dut_valid(dut_valid), .dut_phase(dut_phase),
        .dut_o_valid(dut_o_valid), .dut_o_sin(dut_o_sin),
        .monitor_rxdata(mon_rxdata), .monitor_rxread(mon_rxread), .monitor_rxempty(mon_rxempty),
        .monitor_txdata(mon_txdata), .monitor_txwrite(mon_txwrite), .monitor_txfull(mon_txfull),
        .sem_status({st_uncorr, st_ess, st_inj, st_class, st_corr, st_obs, st_init}),
        .sem_heartbeat(st_heartbeat),
        .eth_clk(clk125), .mmcm_locked(mmcm_locked),
        .gmii_tx_dv(gmii_tx_dv), .gmii_tx_err(gmii_tx_err), .gmii_td(gmii_td));
endmodule

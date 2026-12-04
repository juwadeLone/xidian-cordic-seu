`timescale 1ns/1ps
// Board top of the TMR-D diagnostic build (task 20261121-tmr-d1; TMR-D variant of
// cseu_tmr_top: diagnostic DUT + cseu_harness_tmrd with TMR_STAT).  Derived copy:
// the only changes are the diag DUT, the tmrd harness and the observer wiring.
// Same board, pins, clocking and harness as the frozen cseu_top (plan V2 §2.3; frozen spec
// D008): 100 MHz sysclk on AD12 (SSTL135), UART TX Y26 / RX AA26 (LVCMOS18), 115200 8N1;
// UDP read-back on the RGMII PHYD pins (send only).  The harness skeleton is the unchanged
// cseu_harness: the TMR DUT has the same interface; latency is 14 ce clocks
// (ITER+2: Tc2 uses combinational domain voters and one retained output register).
//
// Hierarchy names are fixed because the pblocks, the frame-column checks and the mapping use them:
//   u_dut      the TMR-D DUT (rtl/tmr/cordic_sin_tc2d.sv)     -> pb_dut_a/b/c + pb_tmr_vot + pb_tmr_diag (u_obs)
//   u_harness  everything else of the user logic                        -> placer's choice, outside u_dut
//   u_sem      SEM 4.1 + ICAPE2 + FRAME_ECCE2 (rtl/harness/sem_wrapper.v, taes, unchanged)
// No reset pin: a power-on counter, as in taes (k7_boot.sv).  Reprogramming restarts everything.
module cseu_tc2d_top #(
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
    wire               dut_obs_clr;
    wire [13:0]        dut_obs_flags;
    wire [31:0]        dut_obs_dis, dut_obs_obs;
    cordic_sin_tc2d u_dut (.clk(clk), .rst(dut_rst), .ce(dut_ce), .i_valid(dut_valid), .i_phase(dut_phase),
                                  .o_valid(dut_o_valid), .o_sin(dut_o_sin),
                                  .obs_clr(dut_obs_clr), .obs_flags(dut_obs_flags),
                                  .obs_dis(dut_obs_dis), .obs_obs(dut_obs_obs));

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
    cseu_harness_tmrd #(.BAUD_DIV(BAUD_DIV), .QUIET_CYC(QUIET_CYC), .GOLDEN_FILE(GOLDEN_FILE),
                   .DUT_LATENCY(14), .DUT_ITER(12)) u_harness (
        .clk(clk), .rst(rst), .uart_rx_i(uart_rx_i), .uart_tx_o(uart_tx_o),
        .dut_rst(dut_rst), .dut_ce(dut_ce), .dut_valid(dut_valid), .dut_phase(dut_phase),
        .dut_o_valid(dut_o_valid), .dut_o_sin(dut_o_sin),
        .dut_obs_clr(dut_obs_clr), .dut_obs_flags(dut_obs_flags),
        .dut_obs_dis(dut_obs_dis), .dut_obs_obs(dut_obs_obs),
        .monitor_rxdata(mon_rxdata), .monitor_rxread(mon_rxread), .monitor_rxempty(mon_rxempty),
        .monitor_txdata(mon_txdata), .monitor_txwrite(mon_txwrite), .monitor_txfull(mon_txfull),
        .sem_status({st_uncorr, st_ess, st_inj, st_class, st_corr, st_obs, st_init}),
        .sem_heartbeat(st_heartbeat),
        .eth_clk(clk125), .mmcm_locked(mmcm_locked),
        .gmii_tx_dv(gmii_tx_dv), .gmii_tx_err(gmii_tx_err), .gmii_td(gmii_td));
endmodule

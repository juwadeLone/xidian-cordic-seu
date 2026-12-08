`timescale 1ns/1ps
// Board top of the partitioned-TMR six-mode CORDIC with the TMR-D observer
// (modes_board task, Stage 2).  Same board structure as cseu_u12_top /
// cseu_rsr_top_v4p_v4; u_dut is cordic_tmr_modes_diag (TRIM=1) which carries the
// watch-only observer, and u_harness is cseu_harness_tmrd_modes.
// Hierarchy names fixed for the pblock / frame-column checks / mapping:
//   u_dut      cordic_tmr_modes_diag       -> pblock pb_dut
//   u_harness  cseu_harness_tmrd_modes     -> everything else of the user logic
//   u_sem      sem_wrapper (SEM 4.1)
module cseu_tmrd_modes_top #(
    parameter integer BAUD_DIV    = 868,
    parameter integer QUIET_CYC   = 200_000,
    parameter [15:0]   MODE       = "CR",
    parameter integer TRIM        = 1,
    parameter         VEC_ROM_FILE = "vec_rom.hex",
    parameter integer ROM_AW      = 15,
    parameter integer ROM_DEPTH   = 32768
) (
    input  wire sysclk,
    input  wire uart_rx_i,
    output wire uart_tx_o,
    // RGMII TX to PHYD (send only)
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

    wire clk125, clk125_90, mmcm_locked;
    cseu_eth_clk u_eth_clk (.clk(clk), .rst(rst), .clk125(clk125), .clk125_90(clk125_90),
                            .locked(mmcm_locked));

    (* ASYNC_REG = "TRUE" *) reg [1:0] rst125_s = 2'b11;
    always @(posedge clk125) rst125_s <= {rst125_s[0], rst | ~mmcm_locked};
    wire rst125 = rst125_s[1];
    wire gmii_tx_dv, gmii_tx_err;
    wire [7:0] gmii_td;
    gmii_to_rgmii u_gmii_rgmii (
        .rst(rst125), .idelay_clk(clk125), .gmii_txc(clk125), .txc_fwd_clk(clk125_90),
        .gmii_tx_dv(gmii_tx_dv), .gmii_tx_err(gmii_tx_err), .gmii_td(gmii_td),
        .rgmii_txc(rgmii_txc), .rgmii_tx_ctl(rgmii_tx_ctl), .rgmii_td(rgmii_txd));

    assign phy_rst_a_o = por_cnt[15];
    assign phy_rst_b_o = por_cnt[15];

    // ---- DUT: partitioned-TMR six-mode kernel + TMR-D observer ----
    wire               dut_rst, dut_ce, dut_valid, dut_o_ready, dut_o_valid;
    wire [11:0]        dut_x, dut_y, dut_z;
    wire [11:0]        dut_o_q0, dut_o_q1;
    wire               dut_obs_clr;
    wire [13:0]        dut_obs_flags;
    wire [31:0]        dut_obs_dis, dut_obs_obs;
    cordic_tmr_modes_diag #(.MODE(MODE), .TRIM(TRIM)) u_dut (
        .clk(clk), .rst(dut_rst), .ce(dut_ce),
        .i_valid(dut_valid), .i_x(dut_x), .i_y(dut_y), .i_z(dut_z),
        .o_ready(dut_o_ready), .o_valid(dut_o_valid), .o_q0(dut_o_q0), .o_q1(dut_o_q1),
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
    cseu_harness_tmrd_modes #(.BAUD_DIV(BAUD_DIV), .QUIET_CYC(QUIET_CYC),
                             .VEC_ROM_FILE(VEC_ROM_FILE), .ROM_AW(ROM_AW), .ROM_DEPTH(ROM_DEPTH)) u_harness (
        .clk(clk), .rst(rst), .uart_rx_i(uart_rx_i), .uart_tx_o(uart_tx_o),
        .dut_rst(dut_rst), .dut_ce(dut_ce), .dut_valid(dut_valid),
        .dut_x(dut_x), .dut_y(dut_y), .dut_z(dut_z), .dut_o_ready(dut_o_ready),
        .dut_o_valid(dut_o_valid), .dut_o_q0(dut_o_q0), .dut_o_q1(dut_o_q1),
        .dut_obs_clr(dut_obs_clr), .dut_obs_flags(dut_obs_flags),
        .dut_obs_dis(dut_obs_dis), .dut_obs_obs(dut_obs_obs),
        .monitor_rxdata(mon_rxdata), .monitor_rxread(mon_rxread), .monitor_rxempty(mon_rxempty),
        .monitor_txdata(mon_txdata), .monitor_txwrite(mon_txwrite), .monitor_txfull(mon_txfull),
        .sem_status({st_uncorr, st_ess, st_inj, st_class, st_corr, st_obs, st_init}),
        .sem_heartbeat(st_heartbeat),
        .eth_clk(clk125), .mmcm_locked(mmcm_locked),
        .gmii_tx_dv(gmii_tx_dv), .gmii_tx_err(gmii_tx_err), .gmii_td(gmii_td));
endmodule

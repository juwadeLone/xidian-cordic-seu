`timescale 1ns/1ps
// ============================================================================================
// Board Top for RSR-v4P v4 (cordic_sin_rsr_v4p_v4: Pre-FF Decoupled Stage Signatures sq_q/vq_q
// + Background All-Link Sweep + Output TMR + Independent sq_r0_q, R_MAX=2, DWELL_FIXED=0)
// on XC7K325T-2FFG900.
//
// Hierarchy names match frozen board constraints (vivado/cseu_top.xdc, cseu_impl.tcl,
// mapping/census_rsr.py):
//   u_dut      cordic_sin_rsr_v4p_v4       -> pblock pb_dut (CLOCKREGION_X0Y1)
//   u_harness  cseu_harness_rsr_v32        -> pblock pb_harness (X0Y2..X1Y6)
//   u_sem      sem_wrapper (SEM 4.1)       -> fixed config primitives + pb_harness
// ============================================================================================
module cseu_rsr_top_v4p_v4 #(
    parameter integer BAUD_DIV  = 868,
    parameter integer QUIET_CYC = 200_000
) (
    input  wire       sysclk,
    input  wire       uart_rx_i,
    output wire       uart_tx_o,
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
    cseu_eth_clk u_eth_clk (
        .clk(clk), .rst(rst), .clk125(clk125), .clk125_90(clk125_90), .locked(mmcm_locked)
    );

    (* ASYNC_REG = "TRUE" *) reg [1:0] rst125_s = 2'b11;
    always @(posedge clk125) rst125_s <= {rst125_s[0], rst | ~mmcm_locked};
    wire rst125 = rst125_s[1];

    wire       gmii_tx_dv, gmii_tx_err;
    wire [7:0] gmii_td;
    gmii_to_rgmii u_gmii_rgmii (
        .rst(rst125), .idelay_clk(clk125), .gmii_txc(clk125), .txc_fwd_clk(clk125_90),
        .gmii_tx_dv(gmii_tx_dv), .gmii_tx_err(gmii_tx_err), .gmii_td(gmii_td),
        .rgmii_txc(rgmii_txc), .rgmii_tx_ctl(rgmii_tx_ctl), .rgmii_td(rgmii_txd)
    );

    assign phy_rst_a_o = por_cnt[15];
    assign phy_rst_b_o = por_cnt[15];

    // ---- DUT (RSR-v4P v4: Pre-FF sq_q + All-Link Sweep + Output TMR, R_MAX=2, DWELL_FIXED=0) ----
    wire               dut_rst, dut_ce, dut_valid, dut_o_ready, dut_o_valid;
    wire [11:0]        dut_phase;
    wire signed [11:0] dut_o_sin;
    wire               dut_rsr_en, dut_rsr_clear, dut_rsr_force_load;
    wire [7:0]         dut_rsr_dwell;
    wire [12:0]        dut_rsr_force_mask, dut_o_mask;
    wire [3:0]         dut_o_pos, dut_o_cpos;
    wire               dut_o_roving, dut_o_alarm, dut_o_coll, dut_o_mis1;
    wire [1:0]         dut_o_alarm_why;

    cordic_sin_rsr_v4p_v4 #(
        .R_MAX(2), .STOP_AT_RMAX(0), .NDEC(2), .SWEEPS(1), .DWELL_FIXED(0)
    ) u_dut (
        .clk(clk), .rst(dut_rst), .ce(dut_ce), .i_valid(dut_valid), .i_phase(dut_phase),
        .o_ready(dut_o_ready), .o_valid(dut_o_valid), .o_sin(dut_o_sin),
        .i_rsr_en(dut_rsr_en), .i_dwell(dut_rsr_dwell), .i_clear(dut_rsr_clear),
        .i_force_mask(dut_rsr_force_mask), .i_force_load(dut_rsr_force_load),
        .o_mask(dut_o_mask), .o_pos(dut_o_pos), .o_cpos(dut_o_cpos),
        .o_roving(dut_o_roving), .o_alarm(dut_o_alarm), .o_alarm_why(dut_o_alarm_why),
        .o_coll(dut_o_coll), .o_mis(dut_o_mis1)
    );

    // ---- Harness-side lightweight event observer (placed in pb_harness, 0 LUTs in u_dut) ----
    reg [12:0] obs_mask_q;
    reg        obs_alarm_q, obs_coll_q;
    reg        obs_ev_v;
    reg [2:0]  obs_ev_type;
    reg [3:0]  obs_ev_stage;
    reg [12:0] obs_ev_cand;
    always @(posedge clk) begin
        obs_ev_v <= 1'b0;
        if (rst || dut_rsr_clear) begin
            obs_mask_q  <= 13'd0;
            obs_alarm_q <= 1'b0;
            obs_coll_q  <= 1'b0;
        end else if (dut_rsr_force_load) begin
            obs_mask_q  <= dut_rsr_force_mask;
            obs_alarm_q <= 1'b0;
            obs_coll_q  <= 1'b0;
        end else begin
            if (dut_o_alarm && !obs_alarm_q) begin
                obs_ev_v     <= 1'b1;
                obs_ev_type  <= 3'd3 + {1'b0, dut_o_alarm_why};
                obs_ev_stage <= {2'd0, dut_o_alarm_why};
                obs_ev_cand  <= dut_o_mask;
            end else if (dut_o_mask != obs_mask_q) begin
                obs_ev_v     <= 1'b1;
                obs_ev_type  <= ((dut_o_mask & obs_mask_q) != obs_mask_q) ? 3'd5 : 3'd1;
                obs_ev_stage <= dut_o_pos;
                obs_ev_cand  <= dut_o_mask;
            end else if (dut_o_coll && !obs_coll_q) begin
                obs_ev_v     <= 1'b1;
                obs_ev_type  <= 3'd0;
                obs_ev_stage <= dut_o_pos;
                obs_ev_cand  <= {9'd0, dut_o_cpos};
            end
            obs_mask_q  <= dut_o_mask;
            obs_alarm_q <= dut_o_alarm;
            obs_coll_q  <= dut_o_coll;
        end
    end

    // ---- SEM 4.1 ----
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
        .monitor_rxdata(mon_rxdata), .monitor_rxread(mon_rxread), .monitor_rxempty(mon_rxempty)
    );

    // ---- Existing RSR v3.2 Harness (100% unmodified) ----
    (* keep_hierarchy = "yes" *)
    cseu_harness_rsr_v32 #(.BAUD_DIV(BAUD_DIV), .QUIET_CYC(QUIET_CYC)) u_harness (
        .clk(clk), .rst(rst), .uart_rx_i(uart_rx_i), .uart_tx_o(uart_tx_o),
        .dut_rst(dut_rst), .dut_ce(dut_ce), .dut_valid(dut_valid), .dut_phase(dut_phase),
        .dut_o_ready(dut_o_ready), .dut_o_valid(dut_o_valid), .dut_o_sin(dut_o_sin),
        .dut_rsr_en(dut_rsr_en), .dut_rsr_dwell(dut_rsr_dwell), .dut_rsr_clear(dut_rsr_clear),
        .dut_rsr_force_mask(dut_rsr_force_mask), .dut_rsr_force_load(dut_rsr_force_load),
        .dut_o_mask(dut_o_mask), .dut_o_pos(dut_o_pos), .dut_o_roving(dut_o_roving),
        .dut_o_cmp({12'd0, dut_rsr_en & dut_o_roving & dut_o_ready}),
        .dut_o_mis({12'd0, dut_o_mis1}),
        .dut_o_ev_valid(obs_ev_v), .dut_o_ev_type(obs_ev_type),
        .dut_o_ev_stage(obs_ev_stage), .dut_o_ev_cand(obs_ev_cand),
        .dut_o_alarm(dut_o_alarm),
        .monitor_rxdata(mon_rxdata), .monitor_rxread(mon_rxread), .monitor_rxempty(mon_rxempty),
        .monitor_txdata(mon_txdata), .monitor_txwrite(mon_txwrite), .monitor_txfull(mon_txfull),
        .sem_status({st_uncorr, st_ess, st_inj, st_class, st_corr, st_obs, st_init}),
        .sem_heartbeat(st_heartbeat),
        .eth_clk(clk125), .mmcm_locked(mmcm_locked),
        .gmii_tx_dv(gmii_tx_dv), .gmii_tx_err(gmii_tx_err), .gmii_td(gmii_td)
    );
endmodule

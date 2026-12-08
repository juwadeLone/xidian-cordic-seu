`timescale 1ns/1ps
// ============================================================================================
// RSR six-mode P2 unprotected 12-stage kernel (REF[12] reference point).
// Same per-mode datapath parameters and R[0] preprocessing as cordic_rsr_modes, without the
// bypass/controller/comparator/TMR wrapper.  Iteration indices are always 0..11.
// ============================================================================================

(* keep_hierarchy = "yes", use_dsp = "no" *)
module cordic_unprot_modes #(
    parameter integer PHASE_W = 12,
    parameter integer NST     = 12,
    parameter integer R_MAX   = 2,
    parameter integer XY_W    = 19,
    parameter integer Z_W     = 18,
    parameter integer OUT_W   = 12,
    parameter [15:0]   MODE   = "CR"
) (
    input  wire                     clk,
    input  wire                     rst,
    input  wire                     ce,
    input  wire                     i_valid,
    input  wire [PHASE_W-1:0]       i_x,
    input  wire [PHASE_W-1:0]       i_y,
    input  wire [PHASE_W-1:0]       i_z,
    output wire                     o_ready,
    output wire                     o_valid,
    output wire signed [OUT_W-1:0]  o_q0,
    output wire signed [OUT_W-1:0]  o_q1
);
    function integer mode_mu(input [15:0] m);
        begin
            case (m)
                "LR", "LV": mode_mu = 0;
                "HR", "HV": mode_mu = -1;
                default:     mode_mu = 1;
            endcase
        end
    endfunction

    function integer mode_vec(input [15:0] m);
        begin
            case (m)
                "CV", "LV", "HV": mode_vec = 1;
                default:          mode_vec = 0;
            endcase
        end
    endfunction

    function [XY_W-1:0] mode_x0(input [15:0] m);
        begin
            case (m)
                "CR":  mode_x0 = 19'h136c3;
                "HR":  mode_x0 = 19'h26a3d;
                default: mode_x0 = {XY_W{1'b0}};
            endcase
        end
    endfunction

    function [51:0] mode_sig(input [15:0] m);
        begin
            case (m)
                "LR", "LV": mode_sig = 52'hdcba987654321;
                "HR", "HV": mode_sig = 52'hcba9876544321;
                default:     mode_sig = 52'hcba9876543210;
            endcase
        end
    endfunction

    function [13*Z_W-1:0] mode_alpha(input [15:0] m);
        begin
            case (m)
                "LR", "LV": mode_alpha = 234'h00008000400020001000080004000200010000800040002000100008000;
                "HR", "HV": mode_alpha = 234'h0001000080004000200010000800040002004100504014202b1058c8c9f;
                default:     mode_alpha = 234'h0000a0005000290014400a300518028c0145c0a2c0511027ed12e408000;
            endcase
        end
    endfunction

    localparam integer MU     = mode_mu(MODE);
    localparam integer VEC    = mode_vec(MODE);
    localparam integer HAS_XY = (MODE != "CR") && (MODE != "HR");
    localparam [XY_W-1:0] X0C = mode_x0(MODE);
    localparam [51:0]      SIG   = mode_sig(MODE);
    localparam [13*Z_W-1:0] ALPHA = mode_alpha(MODE);
    localparam integer Z_GUARD = Z_W - PHASE_W;

    assign o_ready = 1'b1;

    wire           launch = ce & i_valid;
    wire signed [XY_W-1:0] Rx [0:NST];
    wire signed [XY_W-1:0] Ry [0:NST];
    wire signed [Z_W-1:0]  Rz [0:NST];
    wire                   Rn [0:NST];
    wire                   Rv [0:NST];

    // ---- R[0] preprocessing (same as cordic_rsr_modes) ----
    wire [1:0]         q   = i_z[PHASE_W-1 -: 2];
    reg  [PHASE_W-1:0] zq;
    always @(*) begin
        case (q)
            2'd0:    zq = i_z;
            2'd1:    zq = (1 << (PHASE_W - 1)) - i_z;
            2'd2:    zq = i_z - (1 << (PHASE_W - 1));
            default: zq = (1 << PHASE_W) - i_z;
        endcase
    end

    wire signed [XY_W-1:0] x_in_d = $signed({{(XY_W-PHASE_W){i_x[PHASE_W-1]}}, i_x}) <<< 6;
    wire signed [XY_W-1:0] y_in_d = $signed({{(XY_W-PHASE_W){i_y[PHASE_W-1]}}, i_y}) <<< 6;
    wire signed [Z_W-1:0]  z_s_d  = $signed({{(Z_W-PHASE_W){i_z[PHASE_W-1]}}, i_z}) <<< 5;

    wire signed [Z_W-1:0]  z0_d;
    wire signed [XY_W-1:0] x0_d, y0_d;
    wire                   f0_d;
    generate
        if (MODE == "CR") begin : g_r0_cr
            assign z0_d = $signed({{(Z_W-PHASE_W){1'b0}}, zq} << Z_GUARD);
            assign x0_d = X0C;
            assign y0_d = {XY_W{1'b0}};
            assign f0_d = q[1];
        end else if (MODE == "HR") begin : g_r0_hr
            assign z0_d = z_s_d;
            assign x0_d = X0C;
            assign y0_d = {XY_W{1'b0}};
            assign f0_d = 1'b0;
        end else if (MODE == "LR") begin : g_r0_lr
            assign z0_d = z_s_d;
            assign x0_d = x_in_d;
            assign y0_d = y_in_d;
            assign f0_d = 1'b0;
        end else begin : g_r0_vec
            assign z0_d = {Z_W{1'b0}};
            assign x0_d = x_in_d;
            assign y0_d = y_in_d;
            assign f0_d = 1'b0;
        end
    endgenerate

    reg signed [Z_W-1:0]  z0;
    reg signed [XY_W-1:0] x0, y0;
    reg                   neg0, v0;
    always @(posedge clk) begin
        if (ce) begin
            z0   <= z0_d;
            neg0 <= f0_d;
            if (HAS_XY) begin
                x0 <= x0_d;
                y0 <= y0_d;
            end
        end
    end
    always @(posedge clk) begin
        if (rst) v0 <= 1'b0;
        else if (ce) v0 <= launch;
    end

    generate
        if (HAS_XY) begin : g_r0_xy
            assign Rx[0] = x0;
            assign Ry[0] = y0;
        end else begin : g_r0_const
            assign Rx[0] = X0C;
            assign Ry[0] = {XY_W{1'b0}};
        end
    endgenerate
    assign Rz[0] = z0;
    assign Rn[0] = neg0;
    assign Rv[0] = v0;

    // ---- 12 unprotected stages (iteration index = J) ----
    genvar g;
    generate
        for (g = 0; g < NST; g = g + 1) begin : g_st
            rsr_modes_stage #(
                .J(g), .NST(13), .R_MAX(R_MAX), .XY_W(XY_W), .Z_W(Z_W), .SIG_W(10),
                .MU(MU), .VEC(VEC), .SIG(SIG), .ALPHA(ALPHA), .UNPROT(1)
            ) u_st (
                .clk(clk), .rst(rst), .ce(ce),
                .byp(13'b0), .mask(13'b0), .ob_i(1'b0),
                .rb_in(2'd0), .rb_out(),
                .in0_x(Rx[g]), .in0_y(Ry[g]), .in0_z(Rz[g]), .in0_neg(Rn[g]), .in0_v(Rv[g]),
                .in1_x({XY_W{1'b0}}), .in1_y({XY_W{1'b0}}), .in1_z({Z_W{1'b0}}),
                .in1_neg(1'b0), .in1_v(1'b0),
                .in2_x({XY_W{1'b0}}), .in2_y({XY_W{1'b0}}), .in2_z({Z_W{1'b0}}),
                .in2_neg(1'b0), .in2_v(1'b0),
                .in3_x({XY_W{1'b0}}), .in3_y({XY_W{1'b0}}), .in3_z({Z_W{1'b0}}),
                .in3_neg(1'b0), .in3_v(1'b0),
                .sa_o(), .va_o(), .sq_out_o(), .v_out_o(),
                .q_x(Rx[g+1]), .q_y(Ry[g+1]), .q_z(Rz[g+1]), .q_neg(Rn[g+1]), .q_v(Rv[g+1])
            );
        end
    endgenerate

    // ---- Output field select / rounding (single lane, no bypass) ----
    rsr_modes_out_lane #(
        .MODE(MODE), .XY_W(XY_W), .Z_W(Z_W), .OUT_W(OUT_W), .UNPROT(1)
    ) u_out (
        .clk(clk), .rst(rst), .ce(ce),
        .mask_hi(3'b0), .pos(4'd0), .rov_eff(1'b0),
        .x12(Rx[NST]),   .x11({XY_W{1'b0}}), .x10({XY_W{1'b0}}), .x9({XY_W{1'b0}}),
        .y12(Ry[NST]),   .y11({XY_W{1'b0}}), .y10({XY_W{1'b0}}), .y9({XY_W{1'b0}}),
        .z12(Rz[NST]),   .z11({Z_W{1'b0}}),  .z10({Z_W{1'b0}}),  .z9({Z_W{1'b0}}),
        .n12(Rn[NST]),   .n11(1'b0), .n10(1'b0), .n9(1'b0),
        .v12(Rv[NST]),   .v11(1'b0), .v10(1'b0), .v9(1'b0),
        .sin_q(o_q0), .q1_q(o_q1), .valid_q(o_valid)
    );
endmodule

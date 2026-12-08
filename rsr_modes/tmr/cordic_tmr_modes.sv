`timescale 1ns/1ps
// ============================================================================================
// TMR twelve-stage CORDIC, partitioned three-mode (TMR) version for the six RSR modes
// (task campaigns/20261206-lab-rsr-modes-tmr).  Structure follows the Tc control
// (tmr12-v0 d28a44271 rtl/tmr/cordic_sin_tmr12_tri.sv, REGISTER_VOTERS=0, TRIM_VOTERS=0):
// three identical domains gen_dom[0..2], each with combinational input preprocessing
// (u_pre ~ u_fold), R[0] registers for the boundary-0 voted fields only, 12
// rsr_modes_stage instances (UNPROT=1, read-only reuse), one combinational boundary
// voter per boundary per domain, and combinational output rounding (u_round ~
// cordic_tmr12_round).  One terminal voter combines the three domain candidates and
// a single (non-TMR) output register produces o_q0/o_q1/o_valid.
// Numeric behavior is identical to cordic_unprot_modes (12-stage unprotected kernel).
// MODE is a 16-bit parameter (two-character mode name, e.g. "CR" = 16'h4352).
// ============================================================================================

(* keep_hierarchy = "yes", use_dsp = "no" *)
module tmr_modes_pre #(
    parameter [15:0]  MODE    = "CR",
    parameter integer PHASE_W = 12,
    parameter integer XY_W    = 19,
    parameter integer Z_W     = 18
) (
    input  wire                    [PHASE_W-1:0] i_x,
    input  wire                    [PHASE_W-1:0] i_y,
    input  wire                    [PHASE_W-1:0] i_z,
    output wire signed  [XY_W-1:0]            o_x,
    output wire signed  [XY_W-1:0]            o_y,
    output wire signed  [Z_W-1:0]             o_z,
    output wire                               o_neg
);
    function [XY_W-1:0] mode_x0(input [15:0] m);
        begin
            case (m)
                "CR":  mode_x0 = 19'h136c3;
                "HR":  mode_x0 = 19'h26a3d;
                default: mode_x0 = {XY_W{1'b0}};
            endcase
        end
    endfunction

    localparam [XY_W-1:0] X0C     = mode_x0(MODE);
    localparam integer    HAS_XY  = (MODE != "CR") && (MODE != "HR");
    localparam integer    Z_GUARD = Z_W - PHASE_W;

    // Same combinational cone as cordic_unprot_modes R[0] preprocessing (lines 97-137).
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

    assign o_x   = x0_d;
    assign o_y   = y0_d;
    assign o_z   = z0_d;
    assign o_neg = f0_d;
endmodule

(* keep_hierarchy = "yes", use_dsp = "no" *)
module tmr_modes_round #(
    parameter [15:0]  MODE    = "CR",
    parameter integer XY_W    = 19,
    parameter integer Z_W     = 18,
    parameter integer OUT_W   = 12
) (
    input  wire signed [XY_W-1:0] i_x,
    input  wire signed [XY_W-1:0] i_y,
    input  wire signed [Z_W-1:0]  i_z,
    input  wire                   i_neg,
    input  wire                   i_valid,
    output wire [((MODE == "CV" || MODE == "HR" || MODE == "HV") ? (2*OUT_W) : OUT_W):0] o_cand
);
    // Combinational part of rsr_modes_out_lane (UNPROT=1): same field select, same
    // rnd_sat_field, same CR sign flip.  No registers; q1 exists only for the
    // dual-output modes (CV/HR/HV), exactly like the lane's HAS_Q1.
    localparam integer HAS_Q1 = (MODE == "CV" || MODE == "HR" || MODE == "HV");
    localparam integer FIELD_X = 0;
    localparam integer FIELD_Y = 1;
    localparam integer FIELD_Z = 2;
    localparam [1:0] F0 = (MODE == "CR" || MODE == "LR") ? FIELD_Y :
                         (MODE == "LV" ? FIELD_Z : FIELD_X);
    localparam [3:0] S0 = (MODE == "CR" || MODE == "LV" || MODE == "HV") ? 4'd6 : 4'd7;
    localparam [1:0] F1 = (MODE == "HR") ? FIELD_Y : FIELD_Z;
    localparam [3:0] S1 = (MODE == "HR") ? 4'd7 : 4'd6;

    localparam signed [XY_W+1:0] MAXOUT = (1 <<< (OUT_W - 1)) - 1;
    localparam signed [XY_W+1:0] MINOUT = -MAXOUT;

    function signed [XY_W+1:0] ext_field(
        input [1:0] fld,
        input signed [XY_W-1:0] xv,
        input signed [XY_W-1:0] yv,
        input signed [Z_W-1:0]  zv
    );
        begin
            case (fld)
                FIELD_X: ext_field = {{2{xv[XY_W-1]}}, xv};
                FIELD_Y: ext_field = {{2{yv[XY_W-1]}}, yv};
                default: ext_field = {{3{zv[Z_W-1]}}, zv};
            endcase
        end
    endfunction

    function signed [OUT_W-1:0] rnd_sat_field(
        input [1:0] fld,
        input [3:0] sh,
        input signed [XY_W-1:0] xv,
        input signed [XY_W-1:0] yv,
        input signed [Z_W-1:0]  zv
    );
        reg signed [XY_W+1:0] ext;
        reg signed [XY_W+1:0] half;
        reg signed [XY_W+1:0] rr;
        reg signed [XY_W+1:0] rsat;
        begin
            ext  = ext_field(fld, xv, yv, zv);
            half = (sh > 0) ? (21'sd1 <<< (sh - 1)) : 21'sd0;
            rr   = (ext + half) >>> sh;
            rsat = (rr > MAXOUT) ? MAXOUT : ((rr < MINOUT) ? MINOUT : rr);
            rnd_sat_field = rsat[OUT_W-1:0];
        end
    endfunction

    wire signed [OUT_W-1:0] r0 = rnd_sat_field(F0, S0, i_x, i_y, i_z);
    wire signed [OUT_W-1:0] oo0;
    generate
        if (MODE == "CR") begin : g_neg_cr
            assign oo0 = i_neg ? -r0 : r0;
        end else begin : g_neg_none
            assign oo0 = r0;
        end
    endgenerate

    generate
        if (HAS_Q1) begin : g_q1
            wire signed [OUT_W-1:0] r1 = rnd_sat_field(F1, S1, i_x, i_y, i_z);
            assign o_cand = {oo0, r1, i_valid};
        end else begin : g_q0
            assign o_cand = {oo0, i_valid};
        end
    endgenerate
endmodule

(* keep_hierarchy = "yes", use_dsp = "no" *)
module cordic_tmr_modes #(
    parameter integer PHASE_W = 12,
    parameter integer NST     = 12,
    parameter integer R_MAX   = 2,
    parameter integer XY_W    = 19,
    parameter integer Z_W     = 18,
    parameter integer OUT_W   = 12,
    parameter [15:0]   MODE   = "CR",
    parameter integer TRIM    = 0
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

    localparam integer MU      = mode_mu(MODE);
    localparam integer VEC     = mode_vec(MODE);
    localparam integer HAS_XY  = (MODE != "CR") && (MODE != "HR");
    localparam [XY_W-1:0] X0C  = mode_x0(MODE);
    localparam [51:0]      SIG   = mode_sig(MODE);
    localparam [13*Z_W-1:0] ALPHA = mode_alpha(MODE);
    localparam integer HAS_Q1 = (MODE == "CV" || MODE == "HR" || MODE == "HV");
    localparam integer CW     = HAS_Q1 ? (2*OUT_W + 1) : (OUT_W + 1);
    // Boundary-0 voted fields (DESIGN_TMR.md section 2/3): x/y iff HAS_XY, z iff
    // CR/LR/HR, neg iff CR, v always.
    localparam integer V0_Z = (MODE == "CR") || (MODE == "LR") || (MODE == "HR");
    localparam integer V0_N = (MODE == "CR");

    assign o_ready = 1'b1;

    // Boundary register images: [domain][boundary], boundary 0 = R[0],
    // boundary b (1..12) = stage J=b-1 output.
    wire signed [XY_W-1:0] Xb [0:2][0:NST];
    wire signed [XY_W-1:0] Yb [0:2][0:NST];
    wire signed [Z_W-1:0]  Zb [0:2][0:NST];
    wire                   Nb [0:2][0:NST];
    wire                   Vb [0:2][0:NST];

    // Voted-input images per domain per boundary: boundaries 0..11 feed stage J=b
    // inputs; boundary 12 feeds the domain's u_round.  Non-voted fields carry the
    // same constants cordic_unprot_modes feeds (only possible at boundary 0; at
    // boundary 12 unused rounding inputs are tied 0).
    wire signed [XY_W-1:0] vx [0:2][0:NST];
    wire signed [XY_W-1:0] vy [0:2][0:NST];
    wire signed [Z_W-1:0]  vz [0:2][0:NST];
    wire                   vn [0:2][0:NST];
    wire                   vv [0:2][0:NST];
    wire [CW-1:0]          cand [0:2];

    // Voter-trim tables (TRIM=1): generated by rsr_modes/tmr/trim/gen_trim_svh.py
    // from the trim table; RTL never hand-codes bit lists (card section 3.1).
`include "trim_tables.svh"
    // Per-domain compressed R[0] images (TRIM=1 only), zero-extended to 58 bits.
    wire [57:0]           R0C [0:2];

    genvar d, j;
    generate
        for (d = 0; d < 3; d = d + 1) begin : gen_dom
            // ---- domain-local combinational preprocessing (u_fold equivalent) ----
            wire signed [XY_W-1:0] px, py;
            wire signed [Z_W-1:0]  pz;
            wire                   pn;
            (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
            tmr_modes_pre #(
                .MODE(MODE), .PHASE_W(PHASE_W), .XY_W(XY_W), .Z_W(Z_W)
            ) u_pre (
                .i_x(i_x), .i_y(i_y), .i_z(i_z),
                .o_x(px), .o_y(py), .o_z(pz), .o_neg(pn)
            );

            // ---- R[0] registers: only the boundary-0 voted fields ----
            // TRIM=1 (g_r0t): one compressed register holding only the kept bits of
            // the boundary-0 voted fields, in trim_tables.svh pack order
            // (x, y, z, neg, v ascending; v is the top bit and carries the rst).
            // Trimmed bits get no register.  TRIM=0 keeps the original per-field
            // registers byte-identical.
            if (TRIM == 1) begin : g_r0t
                localparam integer W0T = trim_w(MODE, 0);
                wire [57:0] pk0 = trim_pack(MODE, 0, px, py, pz, pn, i_valid);
                (* shreg_extract = "no" *) (* dont_touch = "yes" *) reg [W0T-1:0] r0c;
                always @(posedge clk) begin
                    if (ce) r0c[W0T-2:0] <= pk0[W0T-2:0];
                end
                always @(posedge clk) begin
                    if (rst)     r0c[W0T-1] <= 1'b0;
                    else if (ce) r0c[W0T-1] <= i_valid;
                end
                wire [57:0] r0e = {{(58-W0T){1'b0}}, r0c};
                assign R0C[d]   = r0e;
                assign Xb[d][0] = trim_exp_x(MODE, 0, r0e);
                assign Yb[d][0] = trim_exp_y(MODE, 0, r0e);
                assign Zb[d][0] = trim_exp_z(MODE, 0, r0e);
                assign Nb[d][0] = trim_exp_neg(MODE, 0, r0e);
                assign Vb[d][0] = trim_exp_v(MODE, 0, r0e);
            end
            if (HAS_XY && (TRIM == 0)) begin : g_r0x
                (* dont_touch = "yes" *) reg signed [XY_W-1:0] x0;
                always @(posedge clk) if (ce) x0 <= px;
                assign Xb[d][0] = x0;
            end else if (TRIM == 0) begin : g_r0x_c
                assign Xb[d][0] = X0C;
            end
            if (HAS_XY && (TRIM == 0)) begin : g_r0y
                (* dont_touch = "yes" *) reg signed [XY_W-1:0] y0;
                always @(posedge clk) if (ce) y0 <= py;
                assign Yb[d][0] = y0;
            end else if (TRIM == 0) begin : g_r0y_c
                assign Yb[d][0] = {XY_W{1'b0}};
            end
            if (V0_Z && (TRIM == 0)) begin : g_r0z
                (* dont_touch = "yes" *) reg signed [Z_W-1:0] z0;
                always @(posedge clk) if (ce) z0 <= pz;
                assign Zb[d][0] = z0;
            end else if (TRIM == 0) begin : g_r0z_c
                assign Zb[d][0] = {Z_W{1'b0}};
            end
            if (V0_N && (TRIM == 0)) begin : g_r0n
                (* shreg_extract = "no" *) (* dont_touch = "yes" *) reg n0;
                always @(posedge clk) if (ce) n0 <= pn;
                assign Nb[d][0] = n0;
            end else if (TRIM == 0) begin : g_r0n_c
                assign Nb[d][0] = 1'b0;
            end
            if (TRIM == 0) begin : g_r0v
                (* shreg_extract = "no" *) (* dont_touch = "yes" *) reg v0;
                always @(posedge clk) begin
                    if (rst)     v0 <= 1'b0;
                    else if (ce) v0 <= i_valid;
                end
                assign Vb[d][0] = v0;
            end

            // ---- this domain's 12 unprotected stages (J = 0..11) ----
            for (j = 0; j < NST; j = j + 1) begin : gen_st
                rsr_modes_stage #(
                    .J(j), .NST(13), .R_MAX(R_MAX), .XY_W(XY_W), .Z_W(Z_W), .SIG_W(10),
                    .MU(MU), .VEC(VEC), .SIG(SIG), .ALPHA(ALPHA), .UNPROT(1)
                ) u_st (
                    .clk(clk), .rst(rst), .ce(ce),
                    .byp(13'b0), .mask(13'b0), .ob_i(1'b0),
                    .rb_in(2'd0), .rb_out(),
                    .in0_x(vx[d][j]), .in0_y(vy[d][j]), .in0_z(vz[d][j]),
                    .in0_neg(vn[d][j]), .in0_v(vv[d][j]),
                    .in1_x({XY_W{1'b0}}), .in1_y({XY_W{1'b0}}), .in1_z({Z_W{1'b0}}),
                    .in1_neg(1'b0), .in1_v(1'b0),
                    .in2_x({XY_W{1'b0}}), .in2_y({XY_W{1'b0}}), .in2_z({Z_W{1'b0}}),
                    .in2_neg(1'b0), .in2_v(1'b0),
                    .in3_x({XY_W{1'b0}}), .in3_y({XY_W{1'b0}}), .in3_z({Z_W{1'b0}}),
                    .in3_neg(1'b0), .in3_v(1'b0),
                    .sa_o(), .va_o(), .sq_out_o(), .v_out_o(),
                    .q_x(Xb[d][j+1]), .q_y(Yb[d][j+1]), .q_z(Zb[d][j+1]),
                    .q_neg(Nb[d][j+1]), .q_v(Vb[d][j+1])
                );
            end

            // ---- boundary-0 voter owned by this domain (combinational) ----
            // Field set per DESIGN_TMR.md section 2; non-voted stage-0 inputs get
            // the same constants cordic_unprot_modes uses.
            if ((MODE == "CR") && (TRIM == 0)) begin : g_v0_cr
                wire [19:0] vm;
                (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                tmr_voter #(.W(20)) u_vot (
                    .a({Zb[0][0], Nb[0][0], Vb[0][0]}),
                    .b({Zb[1][0], Nb[1][0], Vb[1][0]}),
                    .c({Zb[2][0], Nb[2][0], Vb[2][0]}), .maj(vm));
                assign vx[d][0] = X0C;
                assign vy[d][0] = {XY_W{1'b0}};
                assign vz[d][0] = vm[19:2];
                assign vn[d][0] = vm[1];
                assign vv[d][0] = vm[0];
            end else if ((MODE == "HR") && (TRIM == 0)) begin : g_v0_hr
                wire [18:0] vm;
                (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                tmr_voter #(.W(19)) u_vot (
                    .a({Zb[0][0], Vb[0][0]}),
                    .b({Zb[1][0], Vb[1][0]}),
                    .c({Zb[2][0], Vb[2][0]}), .maj(vm));
                assign vx[d][0] = X0C;
                assign vy[d][0] = {XY_W{1'b0}};
                assign vz[d][0] = vm[18:1];
                assign vn[d][0] = 1'b0;
                assign vv[d][0] = vm[0];
            end else if ((MODE == "LR") && (TRIM == 0)) begin : g_v0_lr
                wire [56:0] vm;
                (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                tmr_voter #(.W(57)) u_vot (
                    .a({Xb[0][0], Yb[0][0], Zb[0][0], Vb[0][0]}),
                    .b({Xb[1][0], Yb[1][0], Zb[1][0], Vb[1][0]}),
                    .c({Xb[2][0], Yb[2][0], Zb[2][0], Vb[2][0]}), .maj(vm));
                assign vx[d][0] = vm[56:38];
                assign vy[d][0] = vm[37:19];
                assign vz[d][0] = vm[18:1];
                assign vn[d][0] = 1'b0;
                assign vv[d][0] = vm[0];
            end else if (TRIM == 0) begin : g_v0_vec
                // CV, LV, HV: {x, y, v}
                wire [38:0] vm;
                (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                tmr_voter #(.W(39)) u_vot (
                    .a({Xb[0][0], Yb[0][0], Vb[0][0]}),
                    .b({Xb[1][0], Yb[1][0], Vb[1][0]}),
                    .c({Xb[2][0], Yb[2][0], Vb[2][0]}), .maj(vm));
                assign vx[d][0] = vm[38:20];
                assign vy[d][0] = vm[19:1];
                assign vz[d][0] = {Z_W{1'b0}};
                assign vn[d][0] = 1'b0;
                assign vv[d][0] = vm[0];
            end else begin : g_v0t
                // TRIM=1 boundary-0 voter: votes the compressed R[0] images; width is
                // the kept-bit count of this boundary from trim_tables.svh.
                // Non-voted fields get the same constants as TRIM=0.
                localparam integer W0V = trim_w(MODE, 0);
                wire [W0V-1:0] vm;
                (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                tmr_voter #(.W(W0V)) u_vot (
                    .a(R0C[0][W0V-1:0]), .b(R0C[1][W0V-1:0]), .c(R0C[2][W0V-1:0]),
                    .maj(vm));
                wire [57:0] vme = {{(58-W0V){1'b0}}, vm};
                assign vx[d][0] = HAS_XY ? trim_exp_x(MODE, 0, vme) : X0C;
                assign vy[d][0] = HAS_XY ? trim_exp_y(MODE, 0, vme) : {XY_W{1'b0}};
                assign vz[d][0] = V0_Z  ? trim_exp_z(MODE, 0, vme) : {Z_W{1'b0}};
                assign vn[d][0] = trim_exp_neg(MODE, 0, vme);
                assign vv[d][0] = trim_exp_v(MODE, 0, vme);
            end

            // ---- boundaries 1..11: voted fields per card 3.2 ----
            // CR: {x,y,z,neg,v} 58b.  All other modes: {x,y,z,v} 57b — neg is the
            // compile-time constant 0 for non-CR (f0_d = 1'b0 propagates through
            // every stage), so it is not voted and the stage input is tied 0.
            for (j = 1; j <= 11; j = j + 1) begin : gen_votm
                if ((MODE == "CR") && (TRIM == 0)) begin : g_vm_cr
                    wire [57:0] va = {Xb[0][j], Yb[0][j], Zb[0][j], Nb[0][j], Vb[0][j]};
                    wire [57:0] vb = {Xb[1][j], Yb[1][j], Zb[1][j], Nb[1][j], Vb[1][j]};
                    wire [57:0] vc = {Xb[2][j], Yb[2][j], Zb[2][j], Nb[2][j], Vb[2][j]};
                    wire [57:0] vm;
                    (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                    tmr_voter #(.W(58)) u_vot (.a(va), .b(vb), .c(vc), .maj(vm));
                    assign vx[d][j] = vm[57:39];
                    assign vy[d][j] = vm[38:20];
                    assign vz[d][j] = vm[19:2];
                    assign vn[d][j] = vm[1];
                    assign vv[d][j] = vm[0];
                end else if (TRIM == 0) begin : g_vm_nc
                    wire [56:0] va = {Xb[0][j], Yb[0][j], Zb[0][j], Vb[0][j]};
                    wire [56:0] vb = {Xb[1][j], Yb[1][j], Zb[1][j], Vb[1][j]};
                    wire [56:0] vc = {Xb[2][j], Yb[2][j], Zb[2][j], Vb[2][j]};
                    wire [56:0] vm;
                    (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                    tmr_voter #(.W(57)) u_vot (.a(va), .b(vb), .c(vc), .maj(vm));
                    assign vx[d][j] = vm[56:38];
                    assign vy[d][j] = vm[37:19];
                    assign vz[d][j] = vm[18:1];
                    assign vn[d][j] = 1'b0;
                    assign vv[d][j] = vm[0];
                end else begin : g_vmt
                    // TRIM=1 mid-boundary voter: votes only the kept bits; width is
                    // the kept-bit count of this boundary.  Const/unread bits are
                    // re-filled with constants and alias bits with their voted
                    // target bit by the trim_exp_* expansion functions.
                    localparam integer WBV = trim_w(MODE, j);
                    wire [57:0] pa = trim_pack(MODE, j, Xb[0][j], Yb[0][j], Zb[0][j], Nb[0][j], Vb[0][j]);
                    wire [57:0] pb = trim_pack(MODE, j, Xb[1][j], Yb[1][j], Zb[1][j], Nb[1][j], Vb[1][j]);
                    wire [57:0] pc = trim_pack(MODE, j, Xb[2][j], Yb[2][j], Zb[2][j], Nb[2][j], Vb[2][j]);
                    wire [WBV-1:0] vm;
                    (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                    tmr_voter #(.W(WBV)) u_vot (
                        .a(pa[WBV-1:0]), .b(pb[WBV-1:0]), .c(pc[WBV-1:0]), .maj(vm));
                    wire [57:0] vme = {{(58-WBV){1'b0}}, vm};
                    assign vx[d][j] = trim_exp_x(MODE, j, vme);
                    assign vy[d][j] = trim_exp_y(MODE, j, vme);
                    assign vz[d][j] = trim_exp_z(MODE, j, vme);
                    assign vn[d][j] = trim_exp_neg(MODE, j, vme);
                    assign vv[d][j] = trim_exp_v(MODE, j, vme);
                end
            end

            // ---- boundary-12 voter owned by this domain (feeds u_round) ----
            // Only the fields the rounding actually reads are voted (DESIGN_TMR.md).
            if ((MODE == "CR") && (TRIM == 0)) begin : g_v12_cr
                wire [20:0] vm;
                (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                tmr_voter #(.W(21)) u_vot (
                    .a({Yb[0][12], Nb[0][12], Vb[0][12]}),
                    .b({Yb[1][12], Nb[1][12], Vb[1][12]}),
                    .c({Yb[2][12], Nb[2][12], Vb[2][12]}), .maj(vm));
                assign vx[d][12] = {XY_W{1'b0}};
                assign vy[d][12] = vm[20:2];
                assign vz[d][12] = {Z_W{1'b0}};
                assign vn[d][12] = vm[1];
                assign vv[d][12] = vm[0];
            end else if ((MODE == "LR") && (TRIM == 0)) begin : g_v12_lr
                wire [19:0] vm;
                (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                tmr_voter #(.W(20)) u_vot (
                    .a({Yb[0][12], Vb[0][12]}),
                    .b({Yb[1][12], Vb[1][12]}),
                    .c({Yb[2][12], Vb[2][12]}), .maj(vm));
                assign vx[d][12] = {XY_W{1'b0}};
                assign vy[d][12] = vm[19:1];
                assign vz[d][12] = {Z_W{1'b0}};
                assign vn[d][12] = 1'b0;
                assign vv[d][12] = vm[0];
            end else if ((MODE == "LV") && (TRIM == 0)) begin : g_v12_lv
                wire [18:0] vm;
                (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                tmr_voter #(.W(19)) u_vot (
                    .a({Zb[0][12], Vb[0][12]}),
                    .b({Zb[1][12], Vb[1][12]}),
                    .c({Zb[2][12], Vb[2][12]}), .maj(vm));
                assign vx[d][12] = {XY_W{1'b0}};
                assign vy[d][12] = {XY_W{1'b0}};
                assign vz[d][12] = vm[18:1];
                assign vn[d][12] = 1'b0;
                assign vv[d][12] = vm[0];
            end else if ((MODE == "HR") && (TRIM == 0)) begin : g_v12_hr
                wire [38:0] vm;
                (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                tmr_voter #(.W(39)) u_vot (
                    .a({Xb[0][12], Yb[0][12], Vb[0][12]}),
                    .b({Xb[1][12], Yb[1][12], Vb[1][12]}),
                    .c({Xb[2][12], Yb[2][12], Vb[2][12]}), .maj(vm));
                assign vx[d][12] = vm[38:20];
                assign vy[d][12] = vm[19:1];
                assign vz[d][12] = {Z_W{1'b0}};
                assign vn[d][12] = 1'b0;
                assign vv[d][12] = vm[0];
            end else if (TRIM == 0) begin : g_v12_vec
                // CV, HV: {x, z, v}
                wire [37:0] vm;
                (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                tmr_voter #(.W(38)) u_vot (
                    .a({Xb[0][12], Zb[0][12], Vb[0][12]}),
                    .b({Xb[1][12], Zb[1][12], Vb[1][12]}),
                    .c({Xb[2][12], Zb[2][12], Vb[2][12]}), .maj(vm));
                assign vx[d][12] = vm[37:19];
                assign vy[d][12] = {XY_W{1'b0}};
                assign vz[d][12] = vm[18:1];
                assign vn[d][12] = 1'b0;
                assign vv[d][12] = vm[0];
            end else begin : g_v12t
                // TRIM=1 boundary-12 voter: votes only the kept bits of the fields
                // the rounding reads; non-voted fields expand to constant 0, which
                // matches the TRIM=0 ties.
                localparam integer W12V = trim_w(MODE, 12);
                wire [57:0] pa = trim_pack(MODE, 12, Xb[0][12], Yb[0][12], Zb[0][12], Nb[0][12], Vb[0][12]);
                wire [57:0] pb = trim_pack(MODE, 12, Xb[1][12], Yb[1][12], Zb[1][12], Nb[1][12], Vb[1][12]);
                wire [57:0] pc = trim_pack(MODE, 12, Xb[2][12], Yb[2][12], Zb[2][12], Nb[2][12], Vb[2][12]);
                wire [W12V-1:0] vm;
                (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                tmr_voter #(.W(W12V)) u_vot (
                    .a(pa[W12V-1:0]), .b(pb[W12V-1:0]), .c(pc[W12V-1:0]), .maj(vm));
                wire [57:0] vme = {{(58-W12V){1'b0}}, vm};
                assign vx[d][12] = trim_exp_x(MODE, 12, vme);
                assign vy[d][12] = trim_exp_y(MODE, 12, vme);
                assign vz[d][12] = trim_exp_z(MODE, 12, vme);
                assign vn[d][12] = trim_exp_neg(MODE, 12, vme);
                assign vv[d][12] = trim_exp_v(MODE, 12, vme);
            end

            // ---- domain-local combinational rounding (u_round equivalent) ----
            (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
            tmr_modes_round #(
                .MODE(MODE), .XY_W(XY_W), .Z_W(Z_W), .OUT_W(OUT_W)
            ) u_round (
                .i_x(vx[d][12]), .i_y(vy[d][12]), .i_z(vz[d][12]),
                .i_neg(vn[d][12]), .i_valid(vv[d][12]),
                .o_cand(cand[d])
            );
        end
    endgenerate

    // ---- terminal shared voter and one retained output register ----
    wire [CW-1:0] om;
    (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
    tmr_voter #(.W(CW)) u_vot_out (.a(cand[0]), .b(cand[1]), .c(cand[2]), .maj(om));

    (* shreg_extract = "no" *) (* dont_touch = "true" *) reg signed [OUT_W-1:0] q0_r;
    (* shreg_extract = "no" *) (* dont_touch = "true" *) reg                    valid_q;
    always @(posedge clk) begin
        if (ce) q0_r <= om[CW-1 -: OUT_W];
    end
    always @(posedge clk) begin
        if (rst)     valid_q <= 1'b0;
        else if (ce) valid_q <= om[0];
    end
    assign o_valid = valid_q;
    assign o_q0    = q0_r;
    generate
        if (HAS_Q1) begin : g_oq1
            (* shreg_extract = "no" *) (* dont_touch = "true" *) reg signed [OUT_W-1:0] q1_r;
            always @(posedge clk) begin
                if (ce) q1_r <= om[OUT_W:1];
            end
            assign o_q1 = q1_r;
        end else begin : g_oq1_z
            assign o_q1 = {OUT_W{1'b0}};
        end
    endgenerate
endmodule

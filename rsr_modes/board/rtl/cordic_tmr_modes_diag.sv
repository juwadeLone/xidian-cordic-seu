`timescale 1ns/1ps
// Diagnostic TMR six-mode kernel (modes_board task, Stage 2).
// Body is an exact copy of module cordic_tmr_modes from the pinned source
//   /home/xdu/l/cordic_seu_work/20261206-lab-rsr-modes-tmrtrim/src/rsr_modes/tmr/cordic_tmr_modes.sv
// (commit 23a00bca0e0dfc99dbaac61e0699904c831b1f3d, branch rsr-modes-tmrtrim,
//  file SHA-256 597fbcd831b85d8eef88bceaddceda2d8361e4e2d046a9404f41f14d9898c5ff),
// renamed to cordic_tmr_modes_diag and extended with the TMR-D observer ports
// (obs_clr / obs_flags / obs_dis / obs_obs) plus the watch-only observer block
// placed right before u_vot_out.  All generate block and instance names are
// identical (gen_dom, gen_st, g_r0t, g_v0t, gen_votm, gen_vot, g_vt/g_v12t,
// u_pre, u_round, u_vot_out) so pblock regexes and routed comparison match.
// Reuses tmr_modes_pre, tmr_modes_round (same file), rsr_modes_stage,
// tmr_voter and cordic_tmr_obs without redefining them.

(* keep_hierarchy = "yes", use_dsp = "no" *)
module cordic_tmr_modes_diag #(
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
    output wire signed [OUT_W-1:0]  o_q1,
    // TMR-D observer (watch-only; same contract as cordic_sin_tc2d)
    input  wire                     obs_clr,
    output wire [13:0]              obs_flags,
    output wire [31:0]              obs_dis,
    output wire [31:0]              obs_obs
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


    // ---- TMR-D watch-only observer (task modes_board; bus packing per DESIGN_TMR.md) ----
    // obs_bus[j][d] = boundary-j bus of domain d, 58 bits, valid at bit 0:
    //   boundary 0..12: {x, y, z, neg, v} of the boundary registers;
    //   boundary 13:    {zero-extended cand, valid} feeding the terminal voter.
    // Dead (trimmed / non-voted) positions are masked out by OBS_LIVE so the
    // observer compares exactly the bits the voters compare.
`include "mode_obs_live.svh"
    localparam [14*58-1:0] OBS_LIVE = mode_obs_live(MODE);
    wire [57:0] obs_bus [0:13][0:2];
    genvar goj, god;
    generate
        for (goj = 0; goj < 14; goj = goj + 1) begin : g_obs_bus
            for (god = 0; god < 3; god = god + 1) begin : g_obs_d
                if (goj == 0) begin : g_obs_b0
                    assign obs_bus[0][god] =
                        {Xb[god][0], Yb[god][0], Zb[god][0], Nb[god][0], Vb[god][0]}
                        & OBS_LIVE[0 +: 58];
                end else if (goj == 13) begin : g_obs_b13
                    assign obs_bus[13][god] =
                        {{(58-CW){1'b0}}, cand[god]} & OBS_LIVE[13*58 +: 58];
                end else begin : g_obs_bm
                    assign obs_bus[goj][god] =
                        {Xb[god][goj], Yb[god][goj], Zb[god][goj], Nb[god][goj], Vb[god][goj]}
                        & OBS_LIVE[goj*58 +: 58];
                end
            end
        end
    endgenerate

    (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
    cordic_tmr_obs #(.LIVE_MASK(OBS_LIVE)) u_obs (
        .clk(clk), .ce(ce), .clr(obs_clr), .obs_bus(obs_bus),
        .flags(obs_flags), .dis_cycles(obs_dis), .obs_cycles(obs_obs));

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
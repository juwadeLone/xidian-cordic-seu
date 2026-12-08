`timescale 1ns/1ps
// ============================================================================================
// RSR six-mode P2: Silicon-Hardened Pure Bypass + Pre-FF Decoupled Signatures + All-Link Sweep
//             + Output TMR
// --------------------------------------------------------------------------------------------
// Builds directly on v3's low-LUT uniform stage & 4-phase time-muxed comparator while closing
// ALL THREE silicon failure mechanisms exposed by v2 (2,000 shots) & v3 (765 shots):
//   1. Pre-FF Registered Stage Output Signatures (sq_q[9:0] + vq_q) for J = 0..NST-2:
//      Computed from pre-FF adder outputs (d_x, d_y, d_z, a_neg) and registered in independent
//      (* dont_touch = "true" *) FFs. 100% physically decoupled from q_x/q_y/q_z routing trees ->
//      ZERO shared routing branch between sq_out[j] and downstream st[j+1..j+4].in0..in3 ->
//      eliminates ALL v3 stage_reg F_alarm branch-split common-mode cancellations while cutting
//      q_* fanout and removing 1 LUT6 level from the global comparator critical path.
//      Last stage J = NST-1 retains post-FF sq_out_o = sig57(q_x, q_y, q_z, q_neg) (no downstream
//      stages -> zero branch-split risk, while still covering q_y_reg[NST-1] FF faults).
//   2. Background All-Link Sweep (bg_s = 0..NST-1 on cmp_ph == 3):
//      Upgrades v3's ph=3 from top-only (ptop->top) to scanning EVERY active inter-stage link
//      (bg_prev -> bg_s, skipping bypassed stages & c_pos) using u_ctrl's own mask/pos window
//      (independent of top byp[0..12] LUTs). Reuses the existing 3x 12:1 comparator MUXes for
//      ~15 extra LUTs and eliminates:
//        (a) Constant-bit CORDIC stage_reg F_silent faults (e.g. st[1].q_x[13] invisible at pos=2
//            where x2 is constant, yet corrupting pos=0 where st[1] outputs x1),
//        (b) Spurious byp[0..12] LUT-INIT flips at pos != j (v4p2_01833 / v4p3_00194), recovering
//            cleanly via mask[j]=1, and
//        (c) Off-position stage_byp IMUX/MUX faults (v4p2_01476 / v4p3_00359).
//      Also widens ph=2 (!u_valid) suspect from {c} to {p, c} so byp[0] stuck-0 at pos=0 recovers.
//   3. Full Output-Stage TMR (3 independent keep_hierarchy rsr_modes_out_lane copies + 13-bit
//      bitwise majority voter, each decoding b12/b11/b10 locally from mask[12:10]/pos/rov_eff):
//      Eliminates unprotected output rounding/MUX F_silent single points of failure
//      (v4p3_00072 / v4p3_00158 / v4p3_00234, including >32 LSB errors).
//   4. Retains v3's independent pre-fold sq_r0_q / v_r0_q, pre-decoded ob_vec[g] (0 pos pins
//      inside stages), anti-folding (* keep = "true" *) barriers, and single-adder d_z ROM fold.
// ============================================================================================

(* keep_hierarchy = "yes", use_dsp = "no" *)
module rsr_modes_stage #(
    parameter integer J     = 0,
    parameter integer NST   = 13,
    parameter integer R_MAX = 2,
    parameter integer XY_W  = 19,
    parameter integer Z_W   = 18,
    parameter integer SIG_W = 10,
    parameter integer MU    = 1,   // +1 circular, 0 linear, -1 hyperbolic
    parameter integer VEC   = 0,   // 0: rotate (sign of z), 1: vector (sign of y)
    parameter [51:0]        SIG   = 0, // 13 x 4-bit shift amounts, entry k at [4*k +: 4]
    parameter [NST*Z_W-1:0] ALPHA = 0,
    parameter integer      UNPROT = 0   // 1: bare 12-stage kernel (no bypass/ctrl/signatures)
) (
    input  wire                   clk,
    input  wire                   rst,
    input  wire                   ce,
    input  wire [NST-1:0]         byp,        // mask | (rov_eff ? (1 << pos) : 0)
    input  wire [NST-1:0]         mask,       // removed stage bitmask
    input  wire                   ob_i,       // pre-decoded 1-bit: rov_eff && (pos < J)
    input  wire [1:0]             rb_in,      // removed stages below J (capped at 3)
    output wire [1:0]             rb_out,
    // Private input bypass candidates: in0=R[J], in1=R[J-1], in2=R[J-2], in3=R[J-3]
    input  wire signed [XY_W-1:0] in0_x, in0_y,
    input  wire signed [Z_W-1:0]  in0_z,
    input  wire                   in0_neg, in0_v,
    input  wire signed [XY_W-1:0] in1_x, in1_y,
    input  wire signed [Z_W-1:0]  in1_z,
    input  wire                   in1_neg, in1_v,
    input  wire signed [XY_W-1:0] in2_x, in2_y,
    input  wire signed [Z_W-1:0]  in2_z,
    input  wire                   in2_neg, in2_v,
    input  wire signed [XY_W-1:0] in3_x, in3_y,
    input  wire signed [Z_W-1:0]  in3_z,
    input  wire                   in3_neg, in3_v,
    // Uniform dual-point stride-10 signatures (all 13 stages)
    output wire [SIG_W-1:0]       sa_o,
    output wire                   va_o,
    output wire [SIG_W-1:0]       sq_out_o,
    output wire                   v_out_o,
    // Stage output register R[J+1]
    output reg  signed [XY_W-1:0] q_x,
    output reg  signed [XY_W-1:0] q_y,
    output reg  signed [Z_W-1:0]  q_z,
    (* shreg_extract = "no" *) output reg q_neg,
    (* shreg_extract = "no", dont_touch = "true" *) output reg q_v
);
    localparam integer NOPT = R_MAX + 2;
    localparam integer W_W  = 2 * XY_W + Z_W + 1;  // 57 bits

    // Stride-10 mod-10 XOR across {neg, z[17:0], y[18:0], x[18:0]}:
    //   0 aliased contiguous carry bursts for ALL lengths 1..19 (10 LUT6s total).
    function [SIG_W-1:0] sig57(
        input [XY_W-1:0] x,
        input [XY_W-1:0] y,
        input [Z_W-1:0]  z,
        input            neg
    );
        reg [W_W-1:0] w;
        integer k;
        begin
            sig57 = {SIG_W{1'b0}};
            w     = {neg, z, y, x};
            for (k = 0; k < W_W; k = k + 1)
                sig57[k % SIG_W] = sig57[k % SIG_W] ^ w[k];
        end
    endfunction

    // ---- 1. rb chain + kept 2-bit ksel (NO 4-bit g_pos inside stage!) ----
    wire [1:0] rb_q;
    generate
        if (UNPROT == 1) begin : g_rb_unp
            assign rb_q = 2'd0;
        end else if (J == 0) begin : g_rb0
            assign rb_q = 2'd0;
        end else begin : g_rb
            (* shreg_extract = "no" *) reg [1:0] rb_r;
            always @(posedge clk) rb_r <= rb_in;
            assign rb_q = rb_r;
        end
    endgenerate
    wire [2:0] rb_sum = {1'b0, rb_q} + {2'b00, mask[J]};
    assign rb_out = (UNPROT == 0) ? ((rb_sum > (NOPT - 1)) ? 2'd3 : rb_sum[1:0]) : 2'd0;

    wire [1:0] ksel;
    generate
        if (UNPROT == 1) begin : g_ks_unp
            assign ksel = 2'd0;
        end else if (J == 0) begin : g_ks0
            assign ksel = 2'd0;
        end else if (J == 1) begin : g_ks1
            (* keep = "true" *) wire ksel_b0 = rb_q[0] | ob_i;
            assign ksel = {1'b0, ksel_b0};
        end else begin : g_ksk
            (* keep = "true" *) wire [1:0] ksel_k = rb_q + {1'b0, ob_i};
            assign ksel = ksel_k;
        end
    endgenerate

    // ---- 2. Private input bypass MUX with (* keep = "true" *) on sel & outputs for ALL J>=1 ----
    wire signed [XY_W-1:0] a_x, a_y;
    wire signed [Z_W-1:0]  a_z;
    wire                   a_neg, a_v;
    generate
        if (UNPROT == 1) begin : g_in_unp
            assign a_x = in0_x; assign a_y = in0_y; assign a_z = in0_z;
            assign a_neg = in0_neg; assign a_v = in0_v;
        end else if (J == 0) begin : g_in0
            assign a_x = in0_x; assign a_y = in0_y; assign a_z = in0_z;
            assign a_neg = in0_neg; assign a_v = in0_v;
        end else if (J == 1) begin : g_in1
            (* keep = "true" *) wire sel1 = byp[0];
            (* keep = "true" *) wire signed [XY_W-1:0] mx = sel1 ? in1_x   : in0_x;
            (* keep = "true" *) wire signed [XY_W-1:0] my = sel1 ? in1_y   : in0_y;
            (* keep = "true" *) wire signed [Z_W-1:0]  mz = sel1 ? in1_z   : in0_z;
            (* keep = "true" *) wire                   mn = sel1 ? in1_neg : in0_neg;
            (* keep = "true" *) wire                   mv = sel1 ? in1_v   : in0_v;
            assign a_x = mx; assign a_y = my; assign a_z = mz; assign a_neg = mn; assign a_v = mv;
        end else if (J == 2) begin : g_in2
            (* keep = "true" *) wire [1:0] sel2 = !byp[1] ? 2'd0 : (!byp[0] ? 2'd1 : 2'd2);
            (* keep = "true" *) reg signed [XY_W-1:0] mx, my;
            (* keep = "true" *) reg signed [Z_W-1:0]  mz;
            (* keep = "true" *) reg                   mn, mv;
            always @(*) begin
                case (sel2)
                    2'd0:    begin mx = in0_x; my = in0_y; mz = in0_z; mn = in0_neg; mv = in0_v; end
                    2'd1:    begin mx = in1_x; my = in1_y; mz = in1_z; mn = in1_neg; mv = in1_v; end
                    default: begin mx = in2_x; my = in2_y; mz = in2_z; mn = in2_neg; mv = in2_v; end
                endcase
            end
            assign a_x = mx; assign a_y = my; assign a_z = mz; assign a_neg = mn; assign a_v = mv;
        end else begin : g_in3
            wire b1 = byp[J-1];
            wire b2 = byp[J-2];
            wire b3 = byp[J-3];
            (* keep = "true" *) wire [1:0] sel3 = !b1 ? 2'd0 : (!b2 ? 2'd1 : (!b3 ? 2'd2 : 2'd3));
            (* keep = "true" *) reg signed [XY_W-1:0] mx, my;
            (* keep = "true" *) reg signed [Z_W-1:0]  mz;
            (* keep = "true" *) reg                   mn, mv;
            always @(*) begin
                case (sel3)
                    2'd0: begin mx = in0_x; my = in0_y; mz = in0_z; mn = in0_neg; mv = in0_v; end
                    2'd1: begin mx = in1_x; my = in1_y; mz = in1_z; mn = in1_neg; mv = in1_v; end
                    2'd2: begin mx = in2_x; my = in2_y; mz = in2_z; mn = in2_neg; mv = in2_v; end
                    2'd3: begin mx = in3_x; my = in3_y; mz = in3_z; mn = in3_neg; mv = in3_v; end
                endcase
            end
            assign a_x = mx; assign a_y = my; assign a_z = mz; assign a_neg = mn; assign a_v = mv;
        end
    endgenerate

    // ---- 3. Input Stride-10 Signature ----
    generate
        if (UNPROT == 1) begin : g_sa_unp
            assign sa_o = {SIG_W{1'b0}};
            assign va_o = 1'b0;
        end else begin : g_sa
            assign sa_o = sig57(a_x, a_y, a_z, a_neg);
            assign va_o = a_v;
        end
    endgenerate

    // ---- 4. Shift / ALPHA selection (iteration index k = J - ksel) ----
    wire signed [XY_W-1:0] xo [0:NOPT-1];
    wire signed [XY_W-1:0] yo [0:NOPT-1];
    wire signed [Z_W-1:0]  ao [0:NOPT-1];
    genvar g;
    generate
        for (g = 0; g < ((UNPROT == 0) ? NOPT : 0); g = g + 1) begin : g_opt
            if (J - g >= 0) begin : g_ok
                assign xo[g] = a_x >>> SIG[(J - g) * 4 +: 4];
                assign yo[g] = a_y >>> SIG[(J - g) * 4 +: 4];
                assign ao[g] = ALPHA[(J - g) * Z_W +: Z_W];
            end else begin : g_no
                assign xo[g] = a_x;
                assign yo[g] = a_y;
                assign ao[g] = {Z_W{1'b0}};
            end
        end
    endgenerate

    wire signed [XY_W-1:0] xsh, ysh;
    wire signed [Z_W-1:0]  at;
    generate
        if (UNPROT == 1) begin : g_sh_unp
            assign xsh = a_x >>> SIG[J * 4 +: 4];
            assign ysh = a_y >>> SIG[J * 4 +: 4];
            assign at  = ALPHA[J * Z_W +: Z_W];
        end else if (J == 0) begin : g_sh_j0
            assign xsh = xo[0];
            assign ysh = yo[0];
            assign at  = ao[0];
        end else if (J == 1) begin : g_sh_j1
            assign xsh = ksel[0] ? xo[1] : xo[0];
            assign ysh = ksel[0] ? yo[1] : yo[0];
            assign at  = ksel[0] ? ao[1] : ao[0];
        end else begin : g_sh_hi
            reg signed [XY_W-1:0] rxsh, rysh;
            reg signed [Z_W-1:0]  rat;
            always @(*) begin
                case (ksel)
                    2'd0: begin rxsh = xo[0]; rysh = yo[0]; rat = ao[0]; end
                    2'd1: begin rxsh = xo[1]; rysh = yo[1]; rat = ao[1]; end
                    2'd2: begin rxsh = xo[2]; rysh = yo[2]; rat = ao[2]; end
                    2'd3: begin rxsh = xo[3]; rysh = yo[3]; rat = ao[3]; end
                endcase
            end
            assign xsh = rxsh; assign ysh = rysh; assign at = rat;
        end
    endgenerate

    // ---- 5. CORDIC add/sub + output register R[J+1] ----
    wire                   dir = VEC ? ~a_y[XY_W-1] : a_z[Z_W-1];
    wire signed [XY_W-1:0] d_x;
    wire signed [XY_W-1:0] d_y = dir ? (a_y - xsh) : (a_y + xsh);
    generate
        if (MU == 1) begin : g_dx_circ
            assign d_x = dir ? (a_x + ysh) : (a_x - ysh);
        end else if (MU == -1) begin : g_dx_hyp
            assign d_x = dir ? (a_x - ysh) : (a_x + ysh);
        end else begin : g_dx_lin
            assign d_x = a_x;
        end
    endgenerate
    wire signed [Z_W-1:0]  d_z;
    generate
        if (J <= 1) begin : g_dz_lo
            assign d_z = dir ? (a_z + at) : (a_z - at);
        end else begin : g_dz_hi
            wire [Z_W-1:0] at_op = at ^ {Z_W{!dir}};
            wire [Z_W:0]   z_sum = {a_z, !dir} + {at_op, !dir};
            assign d_z = $signed(z_sum[Z_W:1]);
        end
    endgenerate

    always @(posedge clk) begin
        if (ce) begin
            q_x   <= d_x;
            q_y   <= d_y;
            q_z   <= d_z;
            q_neg <= a_neg;
        end
    end
    always @(posedge clk) begin
        if (rst)     q_v <= 1'b0;
        else if (ce) q_v <= a_v;
    end

    // ---- 6. Output Stride-10 Signature ----
    // J < NST-1: Pre-FF registered sq_q / vq_q (physically decoupled from q_x/q_y/q_z routing)
    // J == NST-1: Post-FF combinational sig57(q_x, q_y, q_z, q_neg) (covers q_y_reg[NST-1] FF)
    generate
        if (UNPROT == 1) begin : g_sq_unp
            assign sq_out_o = {SIG_W{1'b0}};
            assign v_out_o  = 1'b0;
        end else if (J < NST - 1) begin : g_sq_pre
            wire [SIG_W-1:0] sq_d = sig57(d_x, d_y, d_z, a_neg);
            (* shreg_extract = "no", dont_touch = "true" *) reg [SIG_W-1:0] sq_q;
            (* shreg_extract = "no", dont_touch = "true" *) reg             vq_q;
            always @(posedge clk) begin
                if (ce) sq_q <= sq_d;
            end
            always @(posedge clk) begin
                if (rst)     vq_q <= 1'b0;
                else if (ce) vq_q <= a_v;
            end
            assign sq_out_o = sq_q;
            assign v_out_o  = vq_q;
        end else begin : g_sq_last
            assign sq_out_o = sig57(q_x, q_y, q_z, q_neg);
            assign v_out_o  = q_v;
        end
    endgenerate
endmodule

// --------------------------------------------------------------------------------------------
// RSR six-mode P2 Output TMR Lane (3x independent instances + bitwise majority voter in top)
// --------------------------------------------------------------------------------------------
(* keep_hierarchy = "yes", use_dsp = "no" *)
module rsr_modes_out_lane #(
    parameter [15:0]  MODE    = "CR",
    parameter integer XY_W    = 19,
    parameter integer Z_W     = 18,
    parameter integer OUT_W   = 12,
    parameter integer UNPROT  = 0
) (
    input  wire                     clk,
    input  wire                     rst,
    input  wire                     ce,
    input  wire [2:0]               mask_hi,   // mask[12:10]
    input  wire [3:0]               pos,
    input  wire                     rov_eff,
    input  wire signed [XY_W-1:0]   x12, x11, x10, x9,
    input  wire signed [XY_W-1:0]   y12, y11, y10, y9,
    input  wire signed [Z_W-1:0]    z12, z11, z10, z9,
    input  wire                     n12, n11, n10, n9,
    input  wire                     v12, v11, v10, v9,
    (* shreg_extract = "no", dont_touch = "true" *) output reg signed [OUT_W-1:0] sin_q,
    output wire signed [OUT_W-1:0] q1_q,
    (* shreg_extract = "no", dont_touch = "true" *) output reg                    valid_q
);
    localparam integer FIELD_X = 0;
    localparam integer FIELD_Y = 1;
    localparam integer FIELD_Z = 2;
    localparam integer HAS_Q1 = (MODE == "CV" || MODE == "HR" || MODE == "HV") ? 1 : 0;
    localparam [1:0] F0 = (MODE == "CR" || MODE == "LR") ? FIELD_Y :
                         (MODE == "LV" ? FIELD_Z : FIELD_X);
    localparam [3:0] S0 = (MODE == "CR" || MODE == "LV" || MODE == "HV") ? 4'd6 : 4'd7;
    localparam [1:0] F1 = (MODE == "HR") ? FIELD_Y : FIELD_Z;
    localparam [3:0] S1 = (MODE == "HR") ? 4'd7 : 4'd6;

    localparam signed [XY_W+1:0] MAXOUT = (1 <<< (OUT_W - 1)) - 1;
    localparam signed [XY_W+1:0] MINOUT = -MAXOUT;

    // Output source select.  Protected lanes (UNPROT == 0) pick among the last-4
    // pipeline taps via local top-3 bypass decode (immune to single top byp LUT
    // SEUs); unprotected lanes (UNPROT == 1) take the final tap directly.
    wire signed [XY_W-1:0] x_src, y_src;
    wire signed [Z_W-1:0]  z_src;
    wire                   n_src, v_src;
    generate
        if (UNPROT == 1) begin : g_out_unp
            assign x_src = x12; assign y_src = y12; assign z_src = z12;
            assign n_src = n12; assign v_src = v12;
        end else begin : g_out_byp
            // Local top-3 bypass decode inside each TMR lane
            wire b12 = mask_hi[2] | (rov_eff & (pos == 4'd12));
            wire b11 = mask_hi[1] | (rov_eff & (pos == 4'd11));
            wire b10 = mask_hi[0] | (rov_eff & (pos == 4'd10));
            wire [1:0] sel_out = !b12 ? 2'd0 : (!b11 ? 2'd1 : (!b10 ? 2'd2 : 2'd3));

            reg signed [XY_W-1:0] rx, ry;
            reg signed [Z_W-1:0]  rz;
            reg                   rn, rv;
            always @(*) begin
                case (sel_out)
                    2'd0: begin rx = x12; ry = y12; rz = z12; rn = n12; rv = v12; end
                    2'd1: begin rx = x11; ry = y11; rz = z11; rn = n11; rv = v11; end
                    2'd2: begin rx = x10; ry = y10; rz = z10; rn = n10; rv = v10; end
                    default: begin rx = x9; ry = y9; rz = z9; rn = n9; rv = v9; end
                endcase
            end
            assign x_src = rx; assign y_src = ry; assign z_src = rz;
            assign n_src = rn; assign v_src = rv;
        end
    endgenerate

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

    wire signed [OUT_W-1:0] r0 = rnd_sat_field(F0, S0, x_src, y_src, z_src);
    wire signed [OUT_W-1:0] r1 = rnd_sat_field(F1, S1, x_src, y_src, z_src);
    // Only CR propagates a quadrant flag (Rn) into the output stage; all other
    // modes keep f = 0, so the sign-flip mux is generated for MODE == "CR" only.
    wire signed [OUT_W-1:0] oo0;
    generate
        if (MODE == "CR") begin : g_neg_cr
            assign oo0 = n_src ? -r0 : r0;
        end else begin : g_neg_none
            assign oo0 = r0;
        end
    endgenerate

    generate
        if (HAS_Q1) begin : g_q1_reg
            (* shreg_extract = "no", dont_touch = "true" *) reg signed [OUT_W-1:0] q1_r;
            always @(posedge clk) begin
                if (ce) q1_r <= r1;
            end
            assign q1_q = q1_r;
        end else begin : g_q1_zero
            assign q1_q = {OUT_W{1'b0}};
        end
    endgenerate

    always @(posedge clk) begin
        if (ce) sin_q <= oo0;
    end
    always @(posedge clk) begin
        if (rst)     valid_q <= 1'b0;
        else if (ce) valid_q <= v_src;
    end
endmodule

// --------------------------------------------------------------------------------------------
// RSR six-mode P2 Global Controller (Unified Single-Channel 2-Element Intersection + All-Link Sweep)
// --------------------------------------------------------------------------------------------
(* keep_hierarchy = "yes", use_dsp = "no" *)
module rsr_modes_ctrl #(
    parameter integer NST          = 13,
    parameter integer R_MAX        = 2,
    parameter integer STOP_AT_RMAX = 0,
    parameter integer FLUSH        = 16,
    parameter integer DRAIN        = 16,
    parameter integer SWEEPS       = 1,
    parameter integer NDEC         = 2,
    parameter integer DWELL_FIXED  = 0
) (
    input  wire           clk,
    input  wire           rst,
    input  wire           ce,
    input  wire           en,
    input  wire [7:0]     dwell,
    input  wire           clear,
    input  wire           force_load,
    input  wire [NST-1:0] force_mask,
    input  wire           in_valid,
    input  wire           mis_in,
    input  wire [1:0]     mis_ph,
    input  wire [3:0]     mis_bg_s,
    input  wire [3:0]     mis_bg_p,
    input  wire           mis_bg_pv,
    output wire [1:0]     cmp_ph_o,
    output wire [3:0]     bg_s_o,
    output wire [3:0]     bg_p_o,
    output wire           bg_pv_o,
    output wire           bg_en_o,
    output wire           ready,
    output wire           launch,
    output wire [NST-1:0] mask,
    output wire [3:0]     pos,
    output wire [3:0]     c_pos,
    output wire [3:0]     u_pos,
    output wire           u_valid,
    output wire           pfix_active,
    output wire           roving_o,
    output wire           alarm_o,
    output wire [1:0]     alarm_why_o,
    output wire           coll_o
);
    localparam [NST-1:0] ALL       = {NST{1'b1}};
    localparam [NST-1:0] ZERO      = {NST{1'b0}};
    localparam integer   NOPT      = R_MAX + 2;
    localparam integer   MAX_ROV   = (STOP_AT_RMAX != 0) ? (R_MAX - 1) : R_MAX;
    localparam [1:0]     PFIX_MASK = (NOPT - 1);
    localparam integer   HW        = (DWELL_FIXED != 0) ? 9 : 12;
    localparam integer   NW        = (NDEC < 2) ? 1 : $clog2(NDEC + 1);
    localparam integer   DW        = $clog2(((DRAIN > FLUSH) ? DRAIN : FLUSH) + 1);

    function [3:0] popc(input [NST-1:0] v);
        integer i;
        begin
            popc = 4'd0;
            for (i = 0; i < NST; i = i + 1)
                popc = popc + {3'd0, v[i]};
        end
    endfunction

    function [NST-1:0] positions_lin(input [NST-1:0] m);
        reg [NST-1:0] act;
        reg           hi;
        integer       j;
        begin
            act = ~m;
            hi  = 1'b0;
            positions_lin = ZERO;
            for (j = NST - 1; j >= 0; j = j - 1) begin
                positions_lin[j] = act[j] & hi;
                hi = hi | act[j];
            end
        end
    endfunction

    // ---- state registers ----
    reg [NST-1:0] mask_r;
    reg [1:0]     rm_cnt;
    reg           cand_a, cand_b;
    reg [3:0]     p, c_r, u_r, sus, pa, pb, tt, tb, bg_s_r;
    reg           uv_r;
    reg [1:0]     cmp_ph_r;
    reg [NW-1:0]  ndec_c;
    reg           dir_up, roving, coll, rv, alarm, armed, tv, rsv;
    reg           s_lo, s_hi, m_lo, m_hi;
    reg           pmove, apend;
    reg [1:0]     apend_why, alarm_why;
    reg [1:0]     pfix_c;
    reg [HW-1:0]  held;
    reg [DW-1:0]  rc, drain_c;
    reg [1:0]     nsw;

    wire [HW-1:0] dwell_v = (DWELL_FIXED != 0) ? 9'd256 : {dwell, 4'd0};
    assign ready       = en ? ((drain_c == {DW{1'b0}}) && (pfix_c == 2'd0)) : 1'b1;
    assign launch      = ce & in_valid & ready;
    assign mask        = mask_r;
    assign pos         = p;
    assign c_pos       = c_r;
    assign u_pos       = u_r;
    assign u_valid     = uv_r;
    assign cmp_ph_o    = cmp_ph_r;
    assign pfix_active = (pfix_c != 2'd0);
    assign roving_o    = roving;
    assign alarm_o     = alarm;
    assign alarm_why_o = alarm_why;
    assign coll_o      = coll;

    // Background all-link sweep decode using u_ctrl's own mask_r & p (independent of top byp LUTs)
    // Shift window pads 4 ones below stage 0 so w_bg[4:0] is always in-bounds with zero X-prop.
    wire [NST-1:0] byp_c  = mask_r | (roving ? ({{(NST-1){1'b0}}, 1'b1} << p) : ZERO);
    wire [NST+3:0] w_bg   = ({byp_c, 4'b1111} >> bg_s_r);
    wire           bg_en  = !w_bg[4] && (bg_s_r != c_r);
    wire [2:0]     bg_off = !w_bg[3] ? 3'd1 :
                            (!w_bg[2] ? 3'd2 :
                            (!w_bg[1] ? 3'd3 :
                            (!w_bg[0] ? 3'd4 : 3'd0)));
    wire           bg_pv  = (bg_off != 3'd0);
    wire [3:0]     bg_p   = bg_s_r - {1'b0, bg_off};
    assign bg_s_o  = bg_s_r;
    assign bg_p_o  = bg_p;
    assign bg_pv_o = bg_pv;
    assign bg_en_o = bg_en;

    // Compact shift-window K=3 neighbour search (exact for popc(mask) <= 2)
    wire [NST-1:0] al   = positions_lin(mask_r);
    wire [NST-1:0] v_up = (pfix_c == 2'd1) ? (~mask_r) : al;
    wire [NST+2:0] w_up = ({3'b000, v_up} >> p);
    wire [NST+2:0] w_dn = ({al, 3'b000}   >> p);
    wire           al_p = w_dn[3];
    wire [1:0]     du   = w_up[1] ? 2'd1 : (w_up[2] ? 2'd2 : (w_up[3] ? 2'd3 : 2'd0));
    wire [1:0]     dd   = w_dn[2] ? 2'd1 : (w_dn[1] ? 2'd2 : (w_dn[0] ? 2'd3 : 2'd0));
    wire           at_hi = (du == 2'd0);
    wire           at_lo = (dd == 2'd0);
    wire [3:0]     s_up  = p + {2'b00, du};
    wire [3:0]     s_dn  = p - {2'b00, dd};

    wire [NST-1:0] nm = (mask_r | ({{(NST-1){1'b0}}, 1'b1} << sus))
                      & (rsv ? ~({{(NST-1){1'b0}}, 1'b1} << tt) : ALL);

    // Decode unified suspect pair (cand_x, cand_y) from the 2-bit phase that fired
    reg [3:0] cand_x, cand_y;
    reg       cand_single;
    always @(*) begin
        cand_single = 1'b0;
        case (mis_ph)
            2'd0: begin // mis_out: {p, c}
                cand_x = p;
                cand_y = c_r;
            end
            2'd1: begin // mis_ap: {u, p} if uv_r else {p}
                cand_x      = uv_r ? u_r : p;
                cand_y      = p;
                cand_single = !uv_r;
            end
            2'd2: begin // mis_ac: {u, c} if uv_r else {p, c} (also covers byp[0] stuck-0 at pos=0)
                cand_x      = uv_r ? u_r : p;
                cand_y      = c_r;
            end
            default: begin // ph=3: background all-link sweep {mis_bg_p, mis_bg_s} or {mis_bg_s}
                cand_x      = mis_bg_pv ? mis_bg_p : mis_bg_s;
                cand_y      = mis_bg_s;
                cand_single = !mis_bg_pv;
            end
        endcase
    end

    wire collect_en = roving && mis_in &&
                      ((drain_c == {DW{1'b0}} && pfix_c == 2'd0) || (drain_c != {DW{1'b0}} && pmove));
    wire hit_a = (pa == cand_x) || (pa == cand_y);
    wire hit_b = (pb == cand_x) || (pb == cand_y);

    // ---- next-state combinational logic ----
    reg [NST-1:0] n_mask;
    reg [1:0]     n_rm_cnt;
    reg           n_ca, n_cb, n_uv;
    reg [3:0]     n_p, n_c, n_u, n_sus, n_pa, n_pb, n_tt, n_tb;
    reg [NW-1:0]  n_ndec;
    reg           n_dir, n_rov, n_coll, n_rv, n_alarm, n_armed, n_tv, n_rsv;
    reg           n_slo, n_shi, n_mlo, n_mhi;
    reg           n_pmove, n_apend;
    reg [1:0]     n_apend_why, n_alarm_why, n_pfix;
    reg [HW-1:0]  n_held, held1;
    reg [DW-1:0]  n_rc, n_drain;
    reg [1:0]     n_nsw;
    reg           dir1, v_rm, v_alarm, armed_o, tv_o;
    reg [3:0]     tb_o, pick_s;

    always @(*) begin
        n_mask      = mask_r;
        n_rm_cnt    = rm_cnt;
        n_ca        = cand_a;
        n_cb        = cand_b;
        n_p         = p;
        n_c         = c_r;
        n_u         = u_r;
        n_uv        = uv_r;
        n_sus       = sus;
        n_pa        = pa;
        n_pb        = pb;
        n_tt        = tt;
        n_tb        = tb;
        n_ndec      = ndec_c;
        n_dir       = dir_up;
        n_rov       = roving;
        n_coll      = coll;
        n_rv        = rv;
        n_alarm     = alarm;
        n_armed     = armed;
        n_tv        = tv;
        n_rsv       = rsv;
        n_slo       = s_lo;
        n_shi       = s_hi;
        n_mlo       = m_lo;
        n_mhi       = m_hi;
        n_pmove     = pmove;
        n_apend     = apend;
        n_apend_why = apend_why;
        n_alarm_why = alarm_why;
        n_pfix      = pfix_c;
        n_held      = held;
        n_rc        = rc;
        n_drain     = drain_c;
        n_nsw       = nsw;
        dir1        = dir_up;
        held1       = held;
        v_rm        = 1'b0;
        v_alarm     = 1'b0;
        armed_o     = 1'b0;
        tv_o        = 1'b0;
        tb_o        = 4'd0;
        pick_s      = 4'd0;

        if (collect_en) begin
            if (!coll) begin
                n_coll = 1'b1;
                n_ca   = 1'b1;
                n_cb   = !cand_single;
                n_pa   = cand_x;
                n_pb   = cand_single ? 4'd0 : cand_y;
                n_slo  = 1'b0;
                n_shi  = 1'b0;
                n_rv   = 1'b0;
                n_nsw  = 2'd0;
            end else begin
                n_ca = cand_a & hit_a;
                n_cb = cand_b & hit_b;
            end
        end

        if (drain_c != {DW{1'b0}}) begin
            n_drain = drain_c - {{(DW-1){1'b0}}, 1'b1};
            if (drain_c == {{(DW-1){1'b0}}, 1'b1}) begin
                if (apend) begin
                    n_alarm     = 1'b1;
                    n_alarm_why = apend_why;
                    n_rov       = 1'b0;
                    n_apend     = 1'b0;
                end else if (pmove) begin
                    if (n_coll) begin
                        n_slo = n_slo | at_lo;
                        n_shi = n_shi | at_hi;
                    end else if (armed) begin
                        n_mlo = m_lo | at_lo;
                        n_mhi = m_hi | at_hi;
                        if ((m_lo | at_lo) && (m_hi | at_hi)) begin
                            n_armed = 1'b0;
                            n_tv    = 1'b0;
                        end
                    end
                    n_p     = dir_up ? s_up : s_dn;
                    n_held  = {HW{1'b0}};
                    n_pmove = 1'b0;
                    n_pfix  = 2'd1;
                end else begin
                    n_mask = nm;
                    if (!rsv) begin
                        if (rm_cnt < 2'd3) n_rm_cnt = rm_cnt + 2'd1;
                        if (rm_cnt >= MAX_ROV[1:0]) n_rov = 1'b0;
                    end
                    n_armed = 1'b1;
                    n_mlo   = 1'b0;
                    n_mhi   = 1'b0;
                    n_rsv   = 1'b0;
                    n_pfix  = PFIX_MASK;
                end
            end
        end else if (pfix_c != 2'd0) begin
            if (roving) begin
                if (pfix_c > 2'd1) begin
                    if (!al_p) begin
                        n_p    = (!at_hi) ? s_up : s_dn;
                        n_held = {HW{1'b0}};
                    end
                end else begin
                    n_c  = s_up;
                    n_u  = at_lo ? 4'd0 : s_dn;
                    n_uv = !at_lo;
                end
            end
            n_pfix = pfix_c - 2'd1;
        end else if (roving) begin
            if (launch) begin
                held1  = (held == {HW{1'b1}}) ? held : (held + 1'b1);
                n_held = held1;
                if (held1 >= dwell_v) begin
                    dir1 = dir_up;
                    if (dir_up ? at_hi : at_lo) dir1 = ~dir_up;
                    n_dir = dir1;
                    if (dir1 ? (!at_hi) : (!at_lo)) begin
                        n_pmove = 1'b1;
                        n_drain = DRAIN[DW-1:0];
                    end
                end
            end

            if (n_coll) begin
                if (!n_rv) begin
                    if (n_slo && n_shi) begin
                        n_rv = 1'b1;
                        n_rc = FLUSH[DW-1:0];
                    end
                end else begin
                    n_rc = rc - {{(DW-1){1'b0}}, 1'b1};
                    if (rc == {{(DW-1){1'b0}}, 1'b1}) begin
                        n_nsw = nsw + 2'd1;
                        if ((n_ca && n_cb) && ({2'd0, nsw} + 4'd1 < SWEEPS[3:0])) begin
                            n_slo = 1'b0;
                            n_shi = 1'b0;
                            n_rv  = 1'b0;
                        end else begin
                            n_coll  = 1'b0;
                            n_rv    = 1'b0;
                            armed_o = armed;
                            n_armed = 1'b0;
                            tv_o    = tv;
                            tb_o    = tb;
                            n_tv    = 1'b0;
                            if (!n_ca && !n_cb) begin
                                n_ndec = (ndec_c == {NW{1'b1}}) ? ndec_c : (ndec_c + 1'b1);
                                if ((NDEC != 0) && (n_ndec >= NDEC[NW-1:0])) begin
                                    v_alarm     = 1'b1;
                                    n_apend     = 1'b1;
                                    n_apend_why = 2'd3;
                                    n_drain     = DRAIN[DW-1:0];
                                end
                            end else if (n_ca ^ n_cb) begin
                                pick_s = n_cb ? n_pb : n_pa;
                                if (tv_o && (pick_s == tb_o)) begin
                                    n_sus   = tb_o;
                                    n_drain = DRAIN[DW-1:0];
                                    n_rsv   = 1'b1;
                                    n_ndec  = {NW{1'b0}};
                                    v_rm    = 1'b1;
                                end else if (rm_cnt >= R_MAX[1:0]) begin
                                    v_alarm     = 1'b1;
                                    n_apend     = 1'b1;
                                    n_apend_why = 2'd2;
                                    n_drain     = DRAIN[DW-1:0];
                                end else begin
                                    n_sus   = pick_s;
                                    n_drain = DRAIN[DW-1:0];
                                    n_rsv   = 1'b0;
                                    n_ndec  = {NW{1'b0}};
                                    v_rm    = 1'b1;
                                end
                            end else begin
                                if (tv_o && ((n_pa == tb_o) || (n_pb == tb_o))) begin
                                    n_sus   = tb_o;
                                    n_drain = DRAIN[DW-1:0];
                                    n_rsv   = 1'b1;
                                    n_ndec  = {NW{1'b0}};
                                    v_rm    = 1'b1;
                                end else if (armed_o && (n_pa < sus) && (sus < n_pb)) begin
                                    v_alarm     = 1'b1;
                                    n_apend     = 1'b1;
                                    n_apend_why = 2'd1;
                                    n_drain     = DRAIN[DW-1:0];
                                end else if (rm_cnt >= R_MAX[1:0]) begin
                                    v_alarm     = 1'b1;
                                    n_apend     = 1'b1;
                                    n_apend_why = 2'd2;
                                    n_drain     = DRAIN[DW-1:0];
                                end else begin
                                    n_sus   = n_pa;
                                    n_drain = DRAIN[DW-1:0];
                                    n_rsv   = 1'b0;
                                    n_ndec  = {NW{1'b0}};
                                    n_tv    = 1'b1;
                                    n_tt    = n_pa;
                                    n_tb    = n_pb;
                                    v_rm    = 1'b1;
                                end
                            end
                        end
                    end
                end
            end

            if (v_rm || v_alarm)
                n_pmove = 1'b0;
        end
    end

    wire [3:0] fm_pc = popc(force_mask);
    // Phase-slip advance: +1 mod 4 normally, +2 every 8th launched sample (uniform 25% coverage, 0 mod-4 lock)
    wire [1:0] cmp_ph_nx = cmp_ph_r + ((launch && (held[2:0] == 3'd7)) ? 2'd2 : 2'd1);
    wire [3:0] bg_s_nx   = (cmp_ph_r == 2'd3) ? ((bg_s_r == (NST - 1)) ? 4'd0 : (bg_s_r + 4'd1)) : bg_s_r;

    always @(posedge clk) begin
        if (rst || clear) begin
            mask_r    <= ZERO;
            rm_cnt    <= 2'd0;
            cand_a    <= 1'b0;
            cand_b    <= 1'b0;
            p         <= 4'd0;
            c_r       <= 4'd1;
            u_r       <= 4'd0;
            uv_r      <= 1'b0;
            cmp_ph_r  <= 2'd0;
            bg_s_r    <= 4'd0;
            sus       <= 4'd0;
            pa        <= 4'd0;
            pb        <= 4'd0;
            tt        <= 4'd0;
            tb        <= 4'd0;
            ndec_c    <= {NW{1'b0}};
            dir_up    <= 1'b1;
            roving    <= 1'b1;
            coll      <= 1'b0;
            rv        <= 1'b0;
            alarm     <= 1'b0;
            armed     <= 1'b0;
            tv        <= 1'b0;
            rsv       <= 1'b0;
            s_lo      <= 1'b0;
            s_hi      <= 1'b0;
            m_lo      <= 1'b0;
            m_hi      <= 1'b0;
            pmove     <= 1'b0;
            apend     <= 1'b0;
            apend_why <= 2'd0;
            alarm_why <= 2'd0;
            pfix_c    <= 2'd0;
            held      <= {HW{1'b0}};
            rc        <= {DW{1'b0}};
            drain_c   <= {DW{1'b0}};
            nsw       <= 2'd0;
        end else if (force_load) begin
            mask_r    <= force_mask;
            rm_cnt    <= (fm_pc > 4'd3) ? 2'd3 : fm_pc[1:0];
            roving    <= (fm_pc <= MAX_ROV[3:0]);
            held      <= {HW{1'b0}};
            coll      <= 1'b0;
            rv        <= 1'b0;
            drain_c   <= {DW{1'b0}};
            pmove     <= 1'b0;
            apend     <= 1'b0;
            apend_why <= 2'd0;
            armed     <= 1'b0;
            tv        <= 1'b0;
            rsv       <= 1'b0;
            ndec_c    <= {NW{1'b0}};
            alarm     <= 1'b0;
            alarm_why <= 2'd0;
            pfix_c    <= PFIX_MASK;
            cmp_ph_r  <= 2'd0;
            bg_s_r    <= 4'd0;
        end else if (ce && en) begin
            mask_r    <= n_mask;
            rm_cnt    <= n_rm_cnt;
            cand_a    <= n_ca;
            cand_b    <= n_cb;
            p         <= n_p;
            c_r       <= n_c;
            u_r       <= n_u;
            uv_r      <= n_uv;
            cmp_ph_r  <= cmp_ph_nx;
            bg_s_r    <= bg_s_nx;
            sus       <= n_sus;
            pa        <= n_pa;
            pb        <= n_pb;
            tt        <= n_tt;
            tb        <= n_tb;
            ndec_c    <= n_ndec;
            dir_up    <= n_dir;
            roving    <= n_rov;
            coll      <= n_coll;
            rv        <= n_rv;
            alarm     <= n_alarm;
            armed     <= n_armed;
            tv        <= n_tv;
            rsv       <= n_rsv;
            s_lo      <= n_slo;
            s_hi      <= n_shi;
            m_lo      <= n_mlo;
            m_hi      <= n_mhi;
            pmove     <= n_pmove;
            apend     <= n_apend;
            apend_why <= n_apend_why;
            alarm_why <= n_alarm_why;
            pfix_c    <= n_pfix;
            held      <= n_held;
            rc        <= n_rc;
            drain_c   <= n_drain;
            nsw       <= n_nsw;
        end
    end
endmodule

// --------------------------------------------------------------------------------------------
// RSR six-mode P2 Datapath Top (i_x/i_y/i_z, o_q0/o_q1, control/status ports match v4)
// --------------------------------------------------------------------------------------------
(* keep_hierarchy = "yes", use_dsp = "no" *)
module cordic_rsr_modes #(
    parameter integer PHASE_W      = 12,
    parameter integer NST          = 13,
    parameter integer R_MAX        = 2,
    parameter integer STOP_AT_RMAX = 0,
    parameter integer XY_W         = 19,
    parameter integer Z_W          = 18,
    parameter integer OUT_W        = 12,
    parameter integer SIG_W        = 10,
    parameter integer NDEC         = 2,
    parameter integer SWEEPS       = 1,
    parameter integer DWELL_FIXED  = 0,
    parameter [15:0]   MODE        = "CR"
) (
    input  wire                     clk,
    input  wire                     rst,
    input  wire                     ce,
    input  wire                     i_valid,
    input  wire [PHASE_W-1:0]       i_z,
    input  wire [PHASE_W-1:0]       i_x,
    input  wire [PHASE_W-1:0]       i_y,
    output wire                     o_ready,
    output wire                     o_valid,
    output wire signed [OUT_W-1:0]  o_q0,
    output wire signed [OUT_W-1:0]  o_q1,
    input  wire                     i_rsr_en,
    input  wire [7:0]               i_dwell,
    input  wire                     i_clear,
    input  wire [NST-1:0]           i_force_mask,
    input  wire                     i_force_load,
    output wire [NST-1:0]           o_mask,
    output wire [3:0]               o_pos,
    output wire [3:0]               o_cpos,
    output wire                     o_roving,
    output wire                     o_alarm,
    output wire [1:0]               o_alarm_why,
    output wire                     o_coll,
    output wire                     o_mis
);
    // ---- Mode-dependent constants (DESIGN.md sections 1-4).  Wrapping is MODE-free. ----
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

    function [NST*Z_W-1:0] mode_alpha(input [15:0] m);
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
    localparam integer HAS_Q1  = (MODE == "CV" || MODE == "HR" || MODE == "HV") ? 1 : 0;
    localparam [XY_W-1:0] X0C  = mode_x0(MODE);
    localparam [51:0]      SIG   = mode_sig(MODE);
    localparam [NST*Z_W-1:0] ALPHA = mode_alpha(MODE);
    localparam integer Z_GUARD = Z_W - PHASE_W;
    localparam integer W_W     = 2 * XY_W + Z_W + 1;

    function [SIG_W-1:0] sig57(
        input [XY_W-1:0] x,
        input [XY_W-1:0] y,
        input [Z_W-1:0]  z,
        input            neg
    );
        reg [W_W-1:0] w;
        integer k;
        begin
            sig57 = {SIG_W{1'b0}};
            w     = {neg, z, y, x};
            for (k = 0; k < W_W; k = k + 1)
                sig57[k % SIG_W] = sig57[k % SIG_W] ^ w[k];
        end
    endfunction

    wire signed [XY_W-1:0] Rx [0:NST];
    wire signed [XY_W-1:0] Ry [0:NST];
    wire signed [Z_W-1:0]  Rz [0:NST];
    wire                   Rn [0:NST];
    wire                   Rv [0:NST];
    wire [1:0]             rb [0:NST];

    wire [SIG_W-1:0] sq_out [0:NST-1];
    wire             v_out  [0:NST-1];
    wire [SIG_W-1:0] sa     [0:NST-1];
    wire             va     [0:NST-1];

    wire           launch;
    wire [NST-1:0] mask;
    wire [3:0]     pos, c_pos, u_pos, bg_s, bg_p;
    wire           u_valid, bg_pv, bg_en;
    wire [1:0]     cmp_ph;
    wire           pfix_active, roving;
    (* shreg_extract = "no" *) reg       mis_r;
    (* shreg_extract = "no" *) reg [1:0] mis_ph_r;
    (* shreg_extract = "no" *) reg [3:0] mis_bg_s_r;
    (* shreg_extract = "no" *) reg [3:0] mis_bg_p_r;
    (* shreg_extract = "no" *) reg       mis_bg_pv_r;

    rsr_modes_ctrl #(
        .NST(NST), .R_MAX(R_MAX), .STOP_AT_RMAX(STOP_AT_RMAX),
        .FLUSH(16), .DRAIN(16), .SWEEPS(SWEEPS), .NDEC(NDEC), .DWELL_FIXED(DWELL_FIXED)
    ) u_ctrl (
        .clk(clk), .rst(rst), .ce(ce), .en(i_rsr_en), .dwell(i_dwell),
        .clear(i_clear), .force_load(i_force_load), .force_mask(i_force_mask),
        .in_valid(i_valid),
        .mis_in(mis_r), .mis_ph(mis_ph_r),
        .mis_bg_s(mis_bg_s_r), .mis_bg_p(mis_bg_p_r), .mis_bg_pv(mis_bg_pv_r),
        .cmp_ph_o(cmp_ph),
        .bg_s_o(bg_s), .bg_p_o(bg_p), .bg_pv_o(bg_pv), .bg_en_o(bg_en),
        .ready(o_ready), .launch(launch), .mask(mask),
        .pos(pos), .c_pos(c_pos), .u_pos(u_pos), .u_valid(u_valid),
        .pfix_active(pfix_active), .roving_o(roving), .alarm_o(o_alarm),
        .alarm_why_o(o_alarm_why), .coll_o(o_coll)
    );
    assign o_mask   = mask;
    assign o_pos    = pos;
    assign o_cpos   = c_pos;
    assign o_roving = roving;
    assign o_mis    = mis_r;

    wire           rov_eff = i_rsr_en & roving;
    wire [NST-1:0] byp     = mask | (rov_eff ? ({{(NST-1){1'b0}}, 1'b1} << pos) : {NST{1'b0}});

    (* keep = "true" *) wire [NST-1:0] ob_vec;
    genvar go;
    generate
        for (go = 0; go < NST; go = go + 1) begin : g_ob
            if (go == 0) begin : g_ob0
                assign ob_vec[0] = 1'b0;
            end else begin : g_obk
                assign ob_vec[go] = rov_eff && (pos < go[3:0]);
            end
        end
    endgenerate

    // ---- R[0]: mode preprocessing + independent pre-fold signature (DESIGN.md 3.3/4) ----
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

    wire [SIG_W-1:0]      sq_r0_d = sig57(x0_d, y0_d, z0_d, f0_d);
    reg  signed [Z_W-1:0]  z0;
    reg  signed [XY_W-1:0] x0, y0;
    (* shreg_extract = "no" *) reg neg0;
    (* shreg_extract = "no", dont_touch = "true" *) reg             v0;
    (* shreg_extract = "no", dont_touch = "true" *) reg [SIG_W-1:0] sq_r0_q;
    (* shreg_extract = "no", dont_touch = "true" *) reg             v_r0_q;
    always @(posedge clk) begin
        if (ce) begin
            z0      <= z0_d;
            neg0    <= f0_d;
            sq_r0_q <= sq_r0_d;
            if (HAS_XY) begin
                x0 <= x0_d;
                y0 <= y0_d;
            end
        end
    end
    always @(posedge clk) begin
        if (rst) begin
            v0     <= 1'b0;
            v_r0_q <= 1'b0;
        end else if (ce) begin
            v0     <= launch;
            v_r0_q <= launch;
        end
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
    assign rb[0] = 2'd0;

    // ---- 13 uniform CORDIC stages ----
    genvar g;
    generate
        for (g = 0; g < NST; g = g + 1) begin : g_st
            wire signed [XY_W-1:0] i1x = (g >= 1) ? Rx[g-1] : {XY_W{1'b0}};
            wire signed [XY_W-1:0] i1y = (g >= 1) ? Ry[g-1] : {XY_W{1'b0}};
            wire signed [Z_W-1:0]  i1z = (g >= 1) ? Rz[g-1] : {Z_W{1'b0}};
            wire                   i1n = (g >= 1) ? Rn[g-1] : 1'b0;
            wire                   i1v = (g >= 1) ? Rv[g-1] : 1'b0;

            wire signed [XY_W-1:0] i2x = (g >= 2) ? Rx[g-2] : {XY_W{1'b0}};
            wire signed [XY_W-1:0] i2y = (g >= 2) ? Ry[g-2] : {XY_W{1'b0}};
            wire signed [Z_W-1:0]  i2z = (g >= 2) ? Rz[g-2] : {Z_W{1'b0}};
            wire                   i2n = (g >= 2) ? Rn[g-2] : 1'b0;
            wire                   i2v = (g >= 2) ? Rv[g-2] : 1'b0;

            wire signed [XY_W-1:0] i3x = (g >= 3) ? Rx[g-3] : {XY_W{1'b0}};
            wire signed [XY_W-1:0] i3y = (g >= 3) ? Ry[g-3] : {XY_W{1'b0}};
            wire signed [Z_W-1:0]  i3z = (g >= 3) ? Rz[g-3] : {Z_W{1'b0}};
            wire                   i3n = (g >= 3) ? Rn[g-3] : 1'b0;
            wire                   i3v = (g >= 3) ? Rv[g-3] : 1'b0;

            rsr_modes_stage #(
                .J(g), .NST(NST), .R_MAX(R_MAX), .XY_W(XY_W), .Z_W(Z_W), .SIG_W(SIG_W),
                .MU(MU), .VEC(VEC), .SIG(SIG), .ALPHA(ALPHA)
            ) u_st (
                .clk(clk), .rst(rst), .ce(ce),
                .byp(byp), .mask(mask), .ob_i(ob_vec[g]),
                .rb_in(rb[g]), .rb_out(rb[g+1]),
                .in0_x(Rx[g]), .in0_y(Ry[g]), .in0_z(Rz[g]), .in0_neg(Rn[g]), .in0_v(Rv[g]),
                .in1_x(i1x),   .in1_y(i1y),   .in1_z(i1z),   .in1_neg(i1n),   .in1_v(i1v),
                .in2_x(i2x),   .in2_y(i2y),   .in2_z(i2z),   .in2_neg(i2n),   .in2_v(i2v),
                .in3_x(i3x),   .in3_y(i3y),   .in3_z(i3z),   .in3_neg(i3n),   .in3_v(i3v),
                .sa_o(sa[g]), .va_o(va[g]),
                .sq_out_o(sq_out[g]), .v_out_o(v_out[g]),
                .q_x(Rx[g+1]), .q_y(Ry[g+1]), .q_z(Rz[g+1]), .q_neg(Rn[g+1]), .q_v(Rv[g+1])
            );
        end
    endgenerate

    // ---- Time-Multiplexed 4-Phase Global Comparator (3 MUXes + 1 Comparator + All-Link Sweep) ----
    reg [3:0] idx_lhs;
    always @(*) begin
        case (cmp_ph)
            2'd0:    idx_lhs = pos;
            2'd1:    idx_lhs = u_pos;
            2'd2:    idx_lhs = u_pos;
            default: idx_lhs = bg_p;
        endcase
    end
    wire use_r0 = (((cmp_ph == 2'd1) || (cmp_ph == 2'd2)) && !u_valid) ||
                  ((cmp_ph == 2'd3) && !bg_pv);

    reg [3:0] idx_sa;
    always @(*) begin
        case (cmp_ph)
            2'd1:    idx_sa = pos;
            2'd2:    idx_sa = c_pos;
            default: idx_sa = bg_s;
        endcase
    end

    // Shared MUX 1: sq_out[0..11]
    reg [SIG_W-1:0] sq_lhs_st;
    reg             v_lhs_st;
    always @(*) begin
        case (idx_lhs)
            4'd0:    begin sq_lhs_st = sq_out[0];  v_lhs_st = v_out[0];  end
            4'd1:    begin sq_lhs_st = sq_out[1];  v_lhs_st = v_out[1];  end
            4'd2:    begin sq_lhs_st = sq_out[2];  v_lhs_st = v_out[2];  end
            4'd3:    begin sq_lhs_st = sq_out[3];  v_lhs_st = v_out[3];  end
            4'd4:    begin sq_lhs_st = sq_out[4];  v_lhs_st = v_out[4];  end
            4'd5:    begin sq_lhs_st = sq_out[5];  v_lhs_st = v_out[5];  end
            4'd6:    begin sq_lhs_st = sq_out[6];  v_lhs_st = v_out[6];  end
            4'd7:    begin sq_lhs_st = sq_out[7];  v_lhs_st = v_out[7];  end
            4'd8:    begin sq_lhs_st = sq_out[8];  v_lhs_st = v_out[8];  end
            4'd9:    begin sq_lhs_st = sq_out[9];  v_lhs_st = v_out[9];  end
            4'd10:   begin sq_lhs_st = sq_out[10]; v_lhs_st = v_out[10]; end
            default: begin sq_lhs_st = sq_out[11]; v_lhs_st = v_out[11]; end
        endcase
    end
    wire [SIG_W-1:0] sig_lhs = use_r0 ? sq_r0_q : sq_lhs_st;
    wire             v_lhs   = use_r0 ? v_r0_q  : v_lhs_st;

    // Shared MUX 2: sq_out[1..12] (for ph=0)
    reg [SIG_W-1:0] sq_rhs_c;
    reg             v_rhs_c;
    always @(*) begin
        case (c_pos)
            4'd1:    begin sq_rhs_c = sq_out[1];  v_rhs_c = v_out[1];  end
            4'd2:    begin sq_rhs_c = sq_out[2];  v_rhs_c = v_out[2];  end
            4'd3:    begin sq_rhs_c = sq_out[3];  v_rhs_c = v_out[3];  end
            4'd4:    begin sq_rhs_c = sq_out[4];  v_rhs_c = v_out[4];  end
            4'd5:    begin sq_rhs_c = sq_out[5];  v_rhs_c = v_out[5];  end
            4'd6:    begin sq_rhs_c = sq_out[6];  v_rhs_c = v_out[6];  end
            4'd7:    begin sq_rhs_c = sq_out[7];  v_rhs_c = v_out[7];  end
            4'd8:    begin sq_rhs_c = sq_out[8];  v_rhs_c = v_out[8];  end
            4'd9:    begin sq_rhs_c = sq_out[9];  v_rhs_c = v_out[9];  end
            4'd10:   begin sq_rhs_c = sq_out[10]; v_rhs_c = v_out[10]; end
            4'd11:   begin sq_rhs_c = sq_out[11]; v_rhs_c = v_out[11]; end
            default: begin sq_rhs_c = sq_out[12]; v_rhs_c = v_out[12]; end
        endcase
    end

    // Shared MUX 3: sa[0..12] (for ph=1,2,3)
    reg [SIG_W-1:0] sa_rhs;
    reg             va_rhs;
    always @(*) begin
        case (idx_sa)
            4'd0:    begin sa_rhs = sa[0];  va_rhs = va[0];  end
            4'd1:    begin sa_rhs = sa[1];  va_rhs = va[1];  end
            4'd2:    begin sa_rhs = sa[2];  va_rhs = va[2];  end
            4'd3:    begin sa_rhs = sa[3];  va_rhs = va[3];  end
            4'd4:    begin sa_rhs = sa[4];  va_rhs = va[4];  end
            4'd5:    begin sa_rhs = sa[5];  va_rhs = va[5];  end
            4'd6:    begin sa_rhs = sa[6];  va_rhs = va[6];  end
            4'd7:    begin sa_rhs = sa[7];  va_rhs = va[7];  end
            4'd8:    begin sa_rhs = sa[8];  va_rhs = va[8];  end
            4'd9:    begin sa_rhs = sa[9];  va_rhs = va[9];  end
            4'd10:   begin sa_rhs = sa[10]; va_rhs = va[10]; end
            4'd11:   begin sa_rhs = sa[11]; va_rhs = va[11]; end
            default: begin sa_rhs = sa[12]; va_rhs = va[12]; end
        endcase
    end

    wire [SIG_W-1:0] sig_rhs    = (cmp_ph == 2'd0) ? sq_rhs_c : sa_rhs;
    wire             v_rhs      = (cmp_ph == 2'd0) ? v_rhs_c  : va_rhs;
    wire             active_cmp = rov_eff & !pfix_active & ((cmp_ph != 2'd3) | bg_en);
    wire             mis_comb   = active_cmp & (v_lhs | v_rhs) & ((v_lhs != v_rhs) | (sig_lhs != sig_rhs));

    always @(posedge clk) begin
        if (rst || i_clear || i_force_load) begin
            mis_r       <= 1'b0;
            mis_ph_r    <= 2'd0;
            mis_bg_s_r  <= 4'd0;
            mis_bg_p_r  <= 4'd0;
            mis_bg_pv_r <= 1'b0;
        end else if (ce) begin
            mis_r       <= mis_comb;
            mis_ph_r    <= cmp_ph;
            mis_bg_s_r  <= bg_s;
            mis_bg_p_r  <= bg_p;
            mis_bg_pv_r <= bg_pv;
        end
    end


    // ---- Full Output-Stage TMR (3 independent lanes + bitwise majority voters) ----
    wire signed [OUT_W-1:0] q0_tmr [0:2];
    wire signed [OUT_W-1:0] q1_tmr [0:2];
    wire                    val_tmr [0:2];
    genvar go_t;
    generate
        for (go_t = 0; go_t < 3; go_t = go_t + 1) begin : g_out
            (* dont_touch = "true" *)
            rsr_modes_out_lane #(
                .MODE(MODE), .XY_W(XY_W), .Z_W(Z_W), .OUT_W(OUT_W)
            ) u_out (
                .clk(clk), .rst(rst), .ce(ce),
                .mask_hi(mask[NST-1 -: 3]), .pos(pos), .rov_eff(rov_eff),
                .x12(Rx[NST]),   .x11(Rx[NST-1]), .x10(Rx[NST-2]), .x9(Rx[NST-3]),
                .y12(Ry[NST]),   .y11(Ry[NST-1]), .y10(Ry[NST-2]), .y9(Ry[NST-3]),
                .z12(Rz[NST]),   .z11(Rz[NST-1]), .z10(Rz[NST-2]), .z9(Rz[NST-3]),
                .n12(Rn[NST]),   .n11(Rn[NST-1]), .n10(Rn[NST-2]), .n9(Rn[NST-3]),
                .v12(Rv[NST]),   .v11(Rv[NST-1]), .v10(Rv[NST-2]), .v9(Rv[NST-3]),
                .sin_q(q0_tmr[go_t]), .q1_q(q1_tmr[go_t]), .valid_q(val_tmr[go_t])
            );
        end
    endgenerate

    assign o_q0 = (q0_tmr[0] & q0_tmr[1]) | (q0_tmr[0] & q0_tmr[2]) | (q0_tmr[1] & q0_tmr[2]);
    generate
        if (HAS_Q1) begin : g_vote_q1
            assign o_q1 = (q1_tmr[0] & q1_tmr[1]) | (q1_tmr[0] & q1_tmr[2]) | (q1_tmr[1] & q1_tmr[2]);
        end else begin : g_vote_q1_zero
            assign o_q1 = {OUT_W{1'b0}};
        end
    endgenerate
    assign o_valid = (val_tmr[0] & val_tmr[1]) | (val_tmr[0] & val_tmr[2]) | (val_tmr[1] & val_tmr[2]);
endmodule

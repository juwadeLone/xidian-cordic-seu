`timescale 1ns/1ps
// Phase -> sin, CORDIC with per-stage triple modular redundancy (TMR), version v0.
// Spec: docs/tmr_baseline/TMR工程方案_v0.md (comparison baseline, plan V4 §3).
// Numeric parameters identical to the frozen C1 (rtl/dut/cordic_sin_c1.sv): ITER 13,
// XY_W 19, Z_W 18, OUT_W 12, ROUND_SHIFT 6, same X0 / ATAN constants.  Functional behaviour
// is bit-exact equal to cordic_sin_pipe (same values, same valid alignment); latency is
// ITER + 2 + ITER ce clocks: voter outputs at boundaries 1..ITER are registered (t3e),
// adding ITER cycles versus the combinational-voter v0/t3d.
//
// Structure (§2.1):
//   - three independent datapath domains dom[0..2] = A/B/C; every iteration stage j = 0..12
//     is a cordic_sin_iter instance per domain (hierarchy u_dut/gen_dom[d].gen_st[j].u_iter);
//   - the quadrant fold is shared combinational logic; its outputs are registered once per
//     domain (input distribution is the shared surface, registers stay per-domain;
//     dont_touch keeps the three banks physically separate, D090).  The fold itself lives
//     in a dedicated u_fold instance (t3f, D094): keep_hierarchy + dont_touch keep its
//     cells under u_tmr/u_fold -- no gen_dom name, so the unchanged pblock rule puts the
//     shared cone in pb_tmr_vot instead of inside domain A;
//   - between every pair of register boundaries a bitwise majority voter (tmr_voter,
//     u_dut/gen_vot[j].u_vot) merges the three domains' (x, y, z, neg, valid) onto the
//     unified inputs of the next stage; boundaries 1..ITER add a voter-output register
//     stage, boundary 0 stays combinational; boundary ITER feeds the shared output
//     rounding/saturation/negation and output register;
//   - voters are unprotected by design: voter/distribution/aggregation faults are the
//     unmasked surface this baseline measures.
//
// Implementation rules (plan V2 §2.1): no DSP, no SRL (shreg_extract "no" on the valid/neg
// chains and the fold registers), keep_hierarchy on every stage and domain.
(* keep_hierarchy = "yes", use_dsp = "no" *)
module cordic_sin_tmr #(
    parameter integer PHASE_W     = 12,
    parameter integer ITER        = 13,
    parameter integer XY_W        = 19,
    parameter integer Z_W         = 18,           // PHASE_W + Z_GUARD
    parameter integer OUT_W       = 12,
    parameter integer ROUND_SHIFT = 6,            // (XY_W - 2) - (OUT_W - 1)
    parameter [XY_W-1:0]     X0   = 0,
    parameter [ITER*Z_W-1:0] ATAN = 0             // ATAN[i] at bits [i*Z_W +: Z_W]
) (
    input  wire                     clk,
    input  wire                     rst,
    input  wire                     ce,
    input  wire                     i_valid,
    input  wire [PHASE_W-1:0]       i_phase,
    output wire                     o_valid,
    output wire signed [OUT_W-1:0]  o_sin
);
    localparam integer Z_GUARD = Z_W - PHASE_W;
    localparam integer VW      = 2 * XY_W + Z_W + 2;   // voted bus: {x, y, z, neg, valid}
    localparam signed [XY_W+1:0] HALF   = {{(XY_W+1){1'b0}}, 1'b1} << (ROUND_SHIFT - 1);
    localparam signed [XY_W+1:0] MAXOUT = ({{(XY_W+1){1'b0}}, 1'b1} << (OUT_W - 1)) - 1;
    localparam signed [XY_W+1:0] MINOUT = -MAXOUT;

    // ---- stage 0: quadrant fold, shared combinational distribution (as cordic_sin_pipe) ----
    // t3f (D094): the fold cone is deliberately shared logic; it gets its own instance so
    // the cells are named u_tmr/u_fold/* (not gen_dom[0]) and land in pb_tmr_vot.
    wire [1:0]         q  = i_phase[PHASE_W-1 -: 2];
    wire [PHASE_W-1:0] zq;
    (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
    cordic_tmr_fold #(.PHASE_W(PHASE_W)) u_fold (
        .i_phase(i_phase), .i_q(q), .o_zq(zq));

    // ---- register boundaries: dx[d][j] .. dv[d][j] = domain d value at boundary j ----
    // j = 0: fold registers (per domain); j = 1..ITER: outputs of iteration j-1.
    wire signed [XY_W-1:0] dx [0:2][0:ITER];
    wire signed [XY_W-1:0] dy [0:2][0:ITER];
    wire signed [Z_W-1:0]  dz [0:2][0:ITER];
    wire                   dn [0:2][0:ITER];
    wire                   dv [0:2][0:ITER];

    // ---- voted (unified) boundary values feeding the next stage / the output ----
    wire signed [XY_W-1:0] vx [0:ITER];
    wire signed [XY_W-1:0] vy [0:ITER];
    wire signed [Z_W-1:0]  vz [0:ITER];
    wire                   vn [0:ITER];
    wire                   vv [0:ITER];

    genvar d, j;
    generate
        // ================= domains A/B/C =================
        for (d = 0; d < 3; d = d + 1) begin : gen_dom
            // fold registers, one copy per domain (input registers stay per-domain, §2.1)
            // dont_touch: t3d showed synthesis merged the three identical banks into one
            // physical copy (D090); keep one physical register set per domain so a fault
            // in a fold register stays inside its domain and voter-0 can mask it.
            (* dont_touch = "yes" *) reg signed [Z_W-1:0] fz;
            (* shreg_extract = "no" *) (* dont_touch = "yes" *) reg fneg;
            (* shreg_extract = "no" *) (* dont_touch = "yes" *) reg fv;
            (* dont_touch = "yes" *) always @(posedge clk) begin
                if (ce) begin
                    fz   <= $signed({{(Z_W-PHASE_W){1'b0}}, zq} << Z_GUARD);
                    fneg <= q[1];
                end
            end
            (* dont_touch = "yes" *) always @(posedge clk) begin
                if (rst)     fv <= 1'b0;
                else if (ce) fv <= i_valid;
            end
            assign dx[d][0] = X0;                 // constants, as cordic_sin_pipe x[0]/y[0]
            assign dy[d][0] = {XY_W{1'b0}};
            assign dz[d][0] = fz;
            assign dn[d][0] = fneg;
            assign dv[d][0] = fv;

            for (j = 0; j < ITER; j = j + 1) begin : gen_st
                cordic_sin_iter #(
                    .SHIFT(j), .XY_W(XY_W), .Z_W(Z_W), .ATAN(ATAN[j*Z_W +: Z_W])
                ) u_iter (
                    .clk(clk), .rst(rst), .ce(ce),
                    .x_in(vx[j]), .y_in(vy[j]), .z_in(vz[j]),
                    .neg_in(vn[j]), .valid_in(vv[j]),
                    .x_out(dx[d][j+1]), .y_out(dy[d][j+1]), .z_out(dz[d][j+1]),
                    .neg_out(dn[d][j+1]), .valid_out(dv[d][j+1]));
            end
        end

        // ================= voters =================
        // boundary 0: fold registers -> (z, neg, valid); x = X0 / y = 0 are constants
        begin : gen_vot0
            localparam integer W0 = Z_W + 2;
            wire [W0-1:0] va0 = {dz[0][0], dn[0][0], dv[0][0]};
            wire [W0-1:0] vb0 = {dz[1][0], dn[1][0], dv[1][0]};
            wire [W0-1:0] vc0 = {dz[2][0], dn[2][0], dv[2][0]};
            wire [W0-1:0] vm0;
            tmr_voter #(.W(W0)) u_vot (.a(va0), .b(vb0), .c(vc0), .maj(vm0));
            assign vz[0]  = vm0[Z_W+1 -: Z_W];
            assign vn[0]  = vm0[1];
            assign vv[0]  = vm0[0];
            assign vx[0]  = X0;
            assign vy[0]  = {XY_W{1'b0}};
        end
        // boundaries 1..ITER: stage outputs -> next stage inputs / output stage
        for (j = 1; j <= ITER; j = j + 1) begin : gen_vot
            wire [VW-1:0] va = {dx[0][j], dy[0][j], dz[0][j], dn[0][j], dv[0][j]};
            wire [VW-1:0] vb = {dx[1][j], dy[1][j], dz[1][j], dn[1][j], dv[1][j]};
            wire [VW-1:0] vc = {dx[2][j], dy[2][j], dz[2][j], dn[2][j], dv[2][j]};
            wire [VW-1:0] vm;
            tmr_voter #(.W(VW)) u_vot (.a(va), .b(vb), .c(vc), .maj(vm));
            // registered voter output (t3e): each domain-to-domain path becomes two
            // half-cones of ~unprotected single-stage depth; uniform +ITER cycles,
            // voted values unchanged (bit-exact).
            (* shreg_extract = "no" *) reg [VW-1:0] vmr;
            always @(posedge clk) begin
                if (ce) vmr <= vm;
            end
            // concat order {x, y, z, neg, valid}: x in bits [VW-1 -: XY_W], then y, z, neg, valid
            assign vx[j] = vmr[VW-1 -: XY_W];
            assign vy[j] = vmr[VW-1-XY_W -: XY_W];
            assign vz[j] = vmr[VW-1-2*XY_W -: Z_W];
            assign vn[j] = vmr[1];
            assign vv[j] = vmr[0];
        end
    endgenerate

    // ---- output: voted last boundary, round half up, symmetric saturation, sign (as C1) ----
    wire signed [XY_W+1:0] y_ext = {{2{vy[ITER][XY_W-1]}}, vy[ITER]};
    wire signed [XY_W+1:0] rr    = (y_ext + HALF) >>> ROUND_SHIFT;
    wire signed [XY_W+1:0] rs    = (rr > MAXOUT) ? MAXOUT : (rr < MINOUT) ? MINOUT : rr;
    wire signed [XY_W+1:0] oo    = vn[ITER] ? -rs : rs;

    reg signed [OUT_W-1:0] sin_q;
    (* shreg_extract = "no" *) reg valid_q;
    always @(posedge clk) begin
        if (ce) sin_q <= oo[OUT_W-1:0];
    end
    always @(posedge clk) begin
        if (rst)     valid_q <= 1'b0;
        else if (ce) valid_q <= vv[ITER];
    end
    assign o_valid = valid_q;
    assign o_sin   = sin_q;
endmodule

// Quadrant fold (stage-0 input distribution): one shared copy feeding the per-domain fold
// registers of all three domains.  Same case logic as the pre-t3f inline block; only the
// structural boundary changed (t3f, D094 -- shared plane, must not be named gen_dom).
(* keep_hierarchy = "yes" *)
module cordic_tmr_fold #(
    parameter integer PHASE_W = 12
) (
    input  wire [PHASE_W-1:0] i_phase,
    input  wire [1:0]        i_q,
    output reg  [PHASE_W-1:0] o_zq
);
    always @(*) begin
        case (i_q)
            2'd0:    o_zq = i_phase;
            2'd1:    o_zq = (1 << (PHASE_W - 1)) - i_phase;
            2'd2:    o_zq = i_phase - (1 << (PHASE_W - 1));
            default: o_zq = (1 << PHASE_W) - i_phase;          // PHASE_W-bit wrap: 2^P - p
        endcase
    end
endmodule

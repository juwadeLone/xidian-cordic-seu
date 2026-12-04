`timescale 1ns/1ps
// Phase -> sin, unrolled pipelined rotation CORDIC (plan V2 §2.1).  Bit-exact reference:
// model/cordic/bitexact.py (same names: PHASE_W, ITER, XY_W, Z_W, OUT_W, ROUND_SHIFT, X0, ATAN).
//
// Pipeline: i_valid/i_phase -> fold register (stage 0) -> one register per iteration -> output
// register.  Latency from i_valid to o_valid = ITER + 2 clocks of ce.  Only the valid chain has a
// reset; data registers have none (plan V2 §2.1).  Every register advances only when ce = 1; the
// harness slows the whole pipeline by asserting ce one clock in m (plan V2 §3.6).
//
// Implementation rules for the DUT (plan V2 §2.1, A2/B2): one hierarchy per iteration
// (KEEP_HIERARCHY), no shift-register extraction on the flag/valid chains (shreg_extract "no"),
// no DSP (use_dsp "no").  The XDC of the build repeats SRL_STYLE/KEEP_HIERARCHY checks.

(* keep_hierarchy = "yes", use_dsp = "no" *)
module cordic_sin_iter #(
    parameter integer SHIFT = 0,
    parameter integer XY_W  = 19,
    parameter integer Z_W   = 18,
    parameter [Z_W-1:0] ATAN = 0
) (
    input  wire                 clk,
    input  wire                 rst,
    input  wire                 ce,
    input  wire signed [XY_W-1:0] x_in,
    input  wire signed [XY_W-1:0] y_in,
    input  wire signed [Z_W-1:0]  z_in,
    input  wire                 neg_in,
    input  wire                 valid_in,
    output reg  signed [XY_W-1:0] x_out,
    output reg  signed [XY_W-1:0] y_out,
    output reg  signed [Z_W-1:0]  z_out,
    (* shreg_extract = "no" *) output reg neg_out,
    (* shreg_extract = "no" *) output reg valid_out
);
    wire                  d   = ~z_in[Z_W-1];            // z >= 0: rotate forward
    wire signed [XY_W-1:0] xsh = x_in >>> SHIFT;
    wire signed [XY_W-1:0] ysh = y_in >>> SHIFT;
    // Sums kept at XY_W / Z_W bits: the wrap of the model is the natural truncation here.
    wire signed [XY_W-1:0] x_nx = d ? (x_in - ysh) : (x_in + ysh);
    wire signed [XY_W-1:0] y_nx = d ? (y_in + xsh) : (y_in - xsh);
    wire signed [Z_W-1:0]  z_nx = d ? (z_in - $signed(ATAN)) : (z_in + $signed(ATAN));

    always @(posedge clk) begin
        if (ce) begin
            x_out   <= x_nx;
            y_out   <= y_nx;
            z_out   <= z_nx;
            neg_out <= neg_in;
        end
    end
    always @(posedge clk) begin
        if (rst)     valid_out <= 1'b0;
        else if (ce) valid_out <= valid_in;
    end
endmodule

(* keep_hierarchy = "yes", use_dsp = "no" *)
module cordic_sin_pipe #(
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
    localparam signed [XY_W+1:0] HALF   = {{(XY_W+1){1'b0}}, 1'b1} << (ROUND_SHIFT - 1);
    localparam signed [XY_W+1:0] MAXOUT = ({{(XY_W+1){1'b0}}, 1'b1} << (OUT_W - 1)) - 1;
    localparam signed [XY_W+1:0] MINOUT = -MAXOUT;

    // ---- stage 0: quadrant fold (registered) ----
    wire [1:0]         q  = i_phase[PHASE_W-1 -: 2];
    reg  [PHASE_W-1:0] zq;
    always @(*) begin
        case (q)
            2'd0:    zq = i_phase;
            2'd1:    zq = (1 << (PHASE_W - 1)) - i_phase;
            2'd2:    zq = i_phase - (1 << (PHASE_W - 1));
            default: zq = (1 << PHASE_W) - i_phase;            // PHASE_W-bit wrap: 2^P - p
        endcase
    end
    reg signed [Z_W-1:0] z0;
    (* shreg_extract = "no" *) reg neg0;
    (* shreg_extract = "no" *) reg valid0;
    always @(posedge clk) begin
        if (ce) begin
            z0   <= $signed({{(Z_W-PHASE_W){1'b0}}, zq} << Z_GUARD);
            neg0 <= q[1];
        end
    end
    always @(posedge clk) begin
        if (rst)     valid0 <= 1'b0;
        else if (ce) valid0 <= i_valid;
    end

    // ---- iterations ----
    wire signed [XY_W-1:0] x [0:ITER];
    wire signed [XY_W-1:0] y [0:ITER];
    wire signed [Z_W-1:0]  z [0:ITER];
    wire                   n [0:ITER];
    wire                   v [0:ITER];
    assign x[0] = X0;
    assign y[0] = {XY_W{1'b0}};
    assign z[0] = z0;
    assign n[0] = neg0;
    assign v[0] = valid0;

    genvar g;
    generate
        for (g = 0; g < ITER; g = g + 1) begin : gen_iter
            cordic_sin_iter #(.SHIFT(g), .XY_W(XY_W), .Z_W(Z_W), .ATAN(ATAN[g*Z_W +: Z_W])) u_iter (
                .clk(clk), .rst(rst), .ce(ce),
                .x_in(x[g]), .y_in(y[g]), .z_in(z[g]), .neg_in(n[g]), .valid_in(v[g]),
                .x_out(x[g+1]), .y_out(y[g+1]), .z_out(z[g+1]), .neg_out(n[g+1]), .valid_out(v[g+1]));
        end
    endgenerate

    // ---- output: round half up, symmetric saturation, then sign ----
    wire signed [XY_W+1:0] y_ext = {{2{y[ITER][XY_W-1]}}, y[ITER]};
    wire signed [XY_W+1:0] r     = (y_ext + HALF) >>> ROUND_SHIFT;
    wire signed [XY_W+1:0] rs    = (r > MAXOUT) ? MAXOUT : (r < MINOUT) ? MINOUT : r;
    wire signed [XY_W+1:0] o     = n[ITER] ? -rs : rs;

    reg signed [OUT_W-1:0] sin_q;
    (* shreg_extract = "no" *) reg valid_q;
    always @(posedge clk) begin
        if (ce) sin_q <= o[OUT_W-1:0];
    end
    always @(posedge clk) begin
        if (rst)     valid_q <= 1'b0;
        else if (ce) valid_q <= v[ITER];
    end
    assign o_valid = valid_q;
    assign o_sin   = sin_q;
endmodule

`timescale 1ns/1ps
// Domain-local final rounding, saturation and sign for the 12-iteration TMR
// controls.  Keeping this small cone as one instance per domain makes its
// post-synthesis hierarchy and pblock ownership explicit; the numeric function
// is unchanged from the inline TMR12-T/Tc/Tc2 logic.
(* keep_hierarchy = "yes", use_dsp = "no" *)
module cordic_tmr12_round #(
    parameter integer XY_W        = 19,
    parameter integer OUT_W       = 12,
    parameter integer ROUND_SHIFT = 6
) (
    input  wire signed [XY_W-1:0] i_y,
    input  wire                   i_neg,
    input  wire                   i_valid,
    output wire      [OUT_W:0]    o_cand
);
    localparam signed [XY_W+1:0] HALF   = {{(XY_W+1){1'b0}}, 1'b1} << (ROUND_SHIFT - 1);
    localparam signed [XY_W+1:0] MAXOUT = ({{(XY_W+1){1'b0}}, 1'b1} << (OUT_W - 1)) - 1;
    localparam signed [XY_W+1:0] MINOUT = -MAXOUT;

    wire signed [XY_W+1:0] y_ext = {{2{i_y[XY_W-1]}}, i_y};
    wire signed [XY_W+1:0] rr    = (y_ext + HALF) >>> ROUND_SHIFT;
    wire signed [XY_W+1:0] rs    = (rr > MAXOUT) ? MAXOUT : (rr < MINOUT) ? MINOUT : rr;
    wire signed [XY_W+1:0] oo    = i_neg ? -rs : rs;
    assign o_cand = {oo[OUT_W-1:0], i_valid};
endmodule

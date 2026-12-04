`timescale 1ns/1ps
// Bitwise majority voter of the TMR CORDIC (docs/tmr_baseline/TMR工程方案_v0.md §2.1).
// Pure combinational: maj = (a & b) | (b & c) | (a & c), one gate per bit, no register —
// the pipeline latency stays identical to cordic_sin_pipe (output delay ITER + 2 ce clocks).
// The voter itself is unprotected by design: a fault here is the measurable unmasked surface.
(* keep_hierarchy = "yes", use_dsp = "no" *)
module tmr_voter #(
    parameter integer W = 1
) (
    input  wire [W-1:0] a,
    input  wire [W-1:0] b,
    input  wire [W-1:0] c,
    output wire [W-1:0] maj
);
    assign maj = (a & b) | (b & c) | (a & c);
endmodule

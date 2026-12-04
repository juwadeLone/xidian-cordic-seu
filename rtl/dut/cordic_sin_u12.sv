`timescale 1ns/1ps
// Unprotected 12-stage baseline DUT (scheme docs/protection_prestudy/12级无防护基线方案_v0.md section 2;
// author 「做 12 级」, 2026-12-02).  One copy of the pipeline with exactly the parameters of one domain of
// rtl/tmr/cordic_sin_tmr12_tc2.sv: ITER 12, the C1 widths, X0 and the first 12 ATAN constants of C1.
// The constants equal model/cordic/spec.py for Params(iterations=12, xy_width=19, z_guard=6,
// out_width=12, amp_minus1=True) (checked by sim/check_u12_constants.py).
// Golden output for every phase code: model/golden/tmr12_expected.hex; latency 14 ce clocks
// (fold register, 12 iteration registers, output register).
// Ports and attributes as rtl/dut/cordic_sin_c1.sv (frozen, unchanged); rtl/dut/cordic_sin_pipe.sv unchanged.
// The instance name u_cordic is the one of C1: the census role rules (mapping/subclasses.py) use it.
(* keep_hierarchy = "yes", use_dsp = "no" *)
module cordic_sin_u12 (
    input  wire               clk,
    input  wire               rst,
    input  wire               ce,
    input  wire               i_valid,
    input  wire [11:0]        i_phase,
    output wire               o_valid,
    output wire signed [11:0] o_sin
);
    cordic_sin_pipe #(
        .PHASE_W(12), .ITER(12), .XY_W(19), .Z_W(18), .OUT_W(12), .ROUND_SHIFT(6),
        .X0(19'h136c3),
        .ATAN(216'h5000290014400a300518028c0145c0a2c0511027ed12e408000)
    ) u_cordic (
        .clk(clk), .rst(rst), .ce(ce), .i_valid(i_valid), .i_phase(i_phase),
        .o_valid(o_valid), .o_sin(o_sin));
endmodule

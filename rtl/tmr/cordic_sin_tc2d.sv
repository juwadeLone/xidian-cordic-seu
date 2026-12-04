`timescale 1ns/1ps
// Tc2-D numeric wrapper: 12 iterations, triplicated combinational voters,
// Tc2 trimmed widths, plus the watch-only cordic_tmr_obs observer.
(* keep_hierarchy = "yes", use_dsp = "no" *)
module cordic_sin_tc2d (
    input  wire               clk,
    input  wire               rst,
    input  wire               ce,
    input  wire               i_valid,
    input  wire [11:0]        i_phase,
    output wire               o_valid,
    output wire signed [11:0] o_sin,
    input  wire               obs_clr,
    output wire [13:0]        obs_flags,
    output wire [31:0]        obs_dis,
    output wire [31:0]        obs_obs
);
    cordic_sin_tmr12_tc2_diag #(
        .PHASE_W(12), .ITER(12), .XY_W(19), .Z_W(18), .OUT_W(12), .ROUND_SHIFT(6),
        .REGISTER_VOTERS(0), .TRIM_VOTERS(1), .X0(19'h136c3),
        .ATAN(216'h5000290014400a300518028c0145c0a2c0511027ed12e408000)
    ) u_tmr (
        .clk(clk), .rst(rst), .ce(ce), .i_valid(i_valid), .i_phase(i_phase),
        .o_valid(o_valid), .o_sin(o_sin),
        .obs_clr(obs_clr), .obs_flags(obs_flags), .obs_dis(obs_dis), .obs_obs(obs_obs));
endmodule

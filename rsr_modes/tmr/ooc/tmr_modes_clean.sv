// ============================================================================================
// RSR six-mode TMR (partitioned three-mode) OOC clean wrapper (Vivado 2018.3,
// xc7k325tffg900-2).  Port/tie style follows P3's cordic_unprot_modes_clean in
// rsr_modes/ooc/modes_clean_wrappers.sv: kernel instance named u_dut, only
// (* use_dsp = "no" *) on the wrapper.  MODE is a 16-bit parameter (two-character
// mode name) propagated to the kernel and bound per build via
// synth_design -generic MODE=<mode>.
// ============================================================================================

(* use_dsp = "no" *)
module cordic_tmr_modes_clean #(
    parameter [15:0] MODE = "CR",
    parameter integer TRIM = 0
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               ce,
    input  wire               i_valid,
    input  wire [11:0]        i_x,
    input  wire [11:0]        i_y,
    input  wire [11:0]        i_z,
    output wire               o_ready,
    output wire               o_valid,
    output wire signed [11:0] o_q0,
    output wire signed [11:0] o_q1
);
    cordic_tmr_modes #(
        .MODE(MODE), .TRIM(TRIM)
    ) u_dut (
        .clk(clk), .rst(rst), .ce(ce),
        .i_valid(i_valid), .i_x(i_x), .i_y(i_y), .i_z(i_z),
        .o_ready(o_ready), .o_valid(o_valid), .o_q0(o_q0), .o_q1(o_q1)
    );
endmodule

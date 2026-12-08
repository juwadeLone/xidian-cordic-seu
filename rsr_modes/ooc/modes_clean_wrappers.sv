// ============================================================================================
// RSR six-mode P3 OOC clean wrappers (Vivado 2018.3, xc7k325tffg900-2).
// Port/tie style follows rsr_v4p/rtl/cordic_sin_rsr_v4p_v4.sv
// cordic_sin_rsr_v4p_v4_clean: control inputs tied to constants, status outputs left on
// unused wires, kernel instance named u_dut.
// MODE is a 16-bit parameter (two-character mode name, e.g. "CR" = 16'h4352)
// propagated to the kernel and bound per build via synth_design -generic MODE=<mode>.
// ============================================================================================

(* use_dsp = "no" *)
module cordic_rsr_modes_clean #(
    parameter [15:0] MODE = "CR"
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
    output wire signed [11:0] o_q1,
    output wire               o_alarm
);
    wire [12:0] unused_mask;
    wire [3:0]  unused_pos, unused_cpos;
    wire        unused_rov, unused_coll, unused_mis;
    wire [1:0]  unused_why;
    cordic_rsr_modes #(
        .R_MAX(2), .STOP_AT_RMAX(0), .NDEC(2), .SWEEPS(1), .DWELL_FIXED(1),
        .MODE(MODE)
    ) u_dut (
        .clk(clk), .rst(rst), .ce(ce),
        .i_valid(i_valid), .i_z(i_z), .i_x(i_x), .i_y(i_y),
        .o_ready(o_ready), .o_valid(o_valid), .o_q0(o_q0), .o_q1(o_q1),
        .i_rsr_en(1'b1), .i_dwell(8'd0), .i_clear(1'b0),
        .i_force_mask(13'd0), .i_force_load(1'b0),
        .o_mask(unused_mask), .o_pos(unused_pos), .o_cpos(unused_cpos),
        .o_roving(unused_rov), .o_alarm(o_alarm), .o_alarm_why(unused_why),
        .o_coll(unused_coll), .o_mis(unused_mis)
    );
endmodule

(* use_dsp = "no" *)
module cordic_unprot_modes_clean #(
    parameter [15:0] MODE = "CR"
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
    cordic_unprot_modes #(
        .MODE(MODE)
    ) u_dut (
        .clk(clk), .rst(rst), .ce(ce),
        .i_valid(i_valid), .i_x(i_x), .i_y(i_y), .i_z(i_z),
        .o_ready(o_ready), .o_valid(o_valid), .o_q0(o_q0), .o_q1(o_q1)
    );
endmodule

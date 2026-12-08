`timescale 1ns/1ps
// TMR-D observer (task 20261121-tmr-d1; spec docs/protection_prestudy/多错误注入实验方案_v0.md
// §3.2): watch-only instrument sitting beside the TMR datapath.  Its outputs go to the host
// (TMR_STAT command) and never feed back into the datapath or the voters.
//
//   input  obs_bus[j][d] = the boundary-j bus of domain d, 58 bits, valid at bit 0:
//          boundary 0:        {18'bz, dn, dv} zero-extended in the wrapper (fold registers);
//          boundary j = 1..13: {dx, dy, dz, dn, dv} of stage j-1.
//   per clock, per boundary:  E_j = OR_i ((a_i ^ b_i) | (a_i ^ c_i))
//                             g_j = ce & (a_valid | b_valid | c_valid)
//                             event_j = E_j & g_j.
//   flags[13:0]    sticky: boundary j saw an event (cleared by clr).
//   dis_cycles     ce clocks with an event at any boundary (saturating).
//   obs_cycles     ce clocks with g_13 (samples reaching boundary 13 = processed samples).
//   clr            synchronous one-pulse clear of flags, both counters and the pipeline.
//
// P_OBS = 2: boundary events are registered once (stage 1), flags/counters update on the
// next clock (stage 2), so every count settles within 2 clocks after the last sample leaves
// boundary 13.  keep_hierarchy + dont_touch: the observer is placed in its own pb_tmr_diag
// pblock (D2).  No SRL, no LUTRAM, no DSP.
(* keep_hierarchy = "yes", dont_touch = "yes", use_dsp = "no" *)
module cordic_tmr_obs #(
    // revision 1 (task 20261121-tmr-d2): only the bits live in the routed t3f are
    // compared; dead positions carry 0 on the bus and produce no compare logic.
    // NPOINT/OBS_POINT default to the original 14-point TMR-D form; Sc-D uses
    // NPOINT=13 and OBS_POINT=12 because its single shared output path has no
    // three-way boundary 13.
    parameter integer NPOINT = 14,
    parameter integer OBS_POINT = 13,
    parameter [NPOINT*58-1:0] LIVE_MASK = {NPOINT{58'h3ffffffffffffff}}
) (
    input  wire        clk,
    input  wire        ce,
    input  wire        clr,
    input  wire [57:0] obs_bus [0:NPOINT-1][0:2],
    output reg  [NPOINT-1:0] flags,
    output reg  [31:0] dis_cycles,
    output reg  [31:0] obs_cycles
);
    // stage 1: per-boundary event / gate, registered (P_OBS stage 1)
    wire [NPOINT-1:0] ev, gv;
    genvar j;
    generate
        for (j = 0; j < NPOINT; j = j + 1) begin : gen_cmp
            wire [57:0] a = obs_bus[j][0];
            wire [57:0] b = obs_bus[j][1];
            wire [57:0] c = obs_bus[j][2];
            wire [57:0] lv = LIVE_MASK[j*58 +: 58];
            assign gv[j] = ce & (a[0] | b[0] | c[0]);
            // ===-gate: data/valid registers have no reset in this design (they flush), so
            // during pipeline fill gv can be X; an X gate must not inject X into ev/flags.
            assign ev[j] = (gv[j] === 1'b1) && (|(((a ^ b) | (a ^ c)) & lv));
        end
    endgenerate

    (* shreg_extract = "no" *) reg [NPOINT-1:0] ev_r;
    (* shreg_extract = "no" *) reg [NPOINT-1:0] gv_r;
    always @(posedge clk) begin
        if (clr) begin
            ev_r <= {NPOINT{1'b0}};
            gv_r <= {NPOINT{1'b0}};
        end else begin
            ev_r <= ev;
            gv_r <= gv;
        end
    end

    // stage 2: sticky flags + saturating counters (P_OBS stage 2)
    always @(posedge clk) begin
        if (clr) begin
            flags      <= {NPOINT{1'b0}};
            dis_cycles <= 32'd0;
            obs_cycles <= 32'd0;
        end else begin
            flags <= flags | ev_r;
            if (|ev_r && dis_cycles != 32'hFFFF_FFFF)
                dis_cycles <= dis_cycles + 32'd1;
            if (gv_r[OBS_POINT] && obs_cycles != 32'hFFFF_FFFF)
                obs_cycles <= obs_cycles + 32'd1;
        end
    end
endmodule

`timescale 1ns/1ps
// 12-iteration CORDIC with per-boundary triplicated voters, for the TMR12-T/Tc
// resource controls.  Numeric parameters and data rounding are those of the TMR
// baseline, with ITER = 12 and ATAN restricted to the first 12 entries.
//
// Structure:
//   - three domains gen_dom[0..2]; each domain has its own quadrant-fold cone,
//     fold registers, 12 iteration stages, boundary voters, voter-output
//     registers (when REGISTER_VOTERS=1), and output rounding/saturation/sign;
//   - at every boundary each domain has its own voter.  All three voters at a
//     boundary see the same three domain inputs, but only the voter owned by
//     domain d feeds domain d's next stage.  keep_hierarchy/dont_touch on the
//     voter instances and voter registers prevent synthesis from merging the
//     three physically separate copies;
//   - boundary 0 voters are combinational, as in the TMR baseline.  For
//     REGISTER_VOTERS=1 the voters at boundaries 1..ITER are registered, giving
//     latency 2*ITER+2 ce clocks; for REGISTER_VOTERS=0 they are combinational,
//     giving latency ITER+2 ce clocks;
//   - the three per-domain {o_sin,o_valid} candidates are combined by one
//     terminal 13-bit voter.  One output register after that voter is retained.
//
// The dont_touch attributes are present only to stop merging of the triplicated
// objects.  Bits with no downstream use (for example x/z at the final boundary)
// are intentionally left available for normal synthesis pruning.
(* keep_hierarchy = "yes", use_dsp = "no" *)
module cordic_sin_tmr12_tc2_diag #(
    parameter integer PHASE_W     = 12,
    parameter integer ITER        = 12,
    parameter integer XY_W        = 19,
    parameter integer Z_W         = 18,
    parameter integer OUT_W       = 12,
    parameter integer ROUND_SHIFT = 6,
    parameter integer REGISTER_VOTERS = 0,
    parameter integer TRIM_VOTERS     = 1,
    parameter [XY_W-1:0]     X0   = 0,
    parameter [ITER*Z_W-1:0] ATAN = 0
) (
    input  wire                     clk,
    input  wire                     rst,
    input  wire                     ce,
    input  wire                     i_valid,
    input  wire [PHASE_W-1:0]       i_phase,
    output wire                     o_valid,
    output wire signed [OUT_W-1:0]  o_sin,
    input  wire                     obs_clr,
    output wire [13:0]              obs_flags,
    output wire [31:0]              obs_dis,
    output wire [31:0]              obs_obs
);
    localparam integer Z_GUARD = Z_W - PHASE_W;
    localparam integer VW      = 2 * XY_W + Z_W + 2;   // {x, y, z, neg, valid}
    localparam integer W0      = Z_W + 2;              // boundary 0: {z, neg, valid}
    localparam signed [XY_W+1:0] HALF   = {{(XY_W+1){1'b0}}, 1'b1} << (ROUND_SHIFT - 1);
    localparam signed [XY_W+1:0] MAXOUT = ({{(XY_W+1){1'b0}}, 1'b1} << (OUT_W - 1)) - 1;
    localparam signed [XY_W+1:0] MINOUT = -MAXOUT;

    wire [1:0] q = i_phase[PHASE_W-1 -: 2];

    // dx/dy/dz/dn/dv[d][j]: domain d stage-register outputs at boundary j.
    wire signed [XY_W-1:0] dx [0:2][0:ITER];
    wire signed [XY_W-1:0] dy [0:2][0:ITER];
    wire signed [Z_W-1:0]  dz [0:2][0:ITER];
    wire                   dn [0:2][0:ITER];
    wire                   dv [0:2][0:ITER];

    // vx/vy/vz/vn/vv[d][j]: boundary j input owned by domain d, after that
    // domain's voter (and after its voter register when REGISTER_VOTERS=1).
    wire signed [XY_W-1:0] vx [0:2][0:ITER];
    wire signed [XY_W-1:0] vy [0:2][0:ITER];
    wire signed [Z_W-1:0]  vz [0:2][0:ITER];
    wire                   vn [0:2][0:ITER];
    wire                   vv [0:2][0:ITER];

    // Per-domain final output candidates before the terminal voter: 12 data bits
    // plus valid in bit 0.
    wire [OUT_W:0] cand [0:2];

    genvar d, j;
    generate
        for (d = 0; d < 3; d = d + 1) begin : gen_dom
            // ---- domain-local quadrant fold and fold registers ----
            wire [PHASE_W-1:0] zq;
            (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
            cordic_tmr_fold #(.PHASE_W(PHASE_W)) u_fold (
                .i_phase(i_phase), .i_q(q), .o_zq(zq));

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
            assign dx[d][0] = X0;
            assign dy[d][0] = {XY_W{1'b0}};
            assign dz[d][0] = fz;
            assign dn[d][0] = fneg;
            assign dv[d][0] = fv;

            // ---- boundary-0 voter owned by this domain (combinational, as t3f) ----
            wire [W0-1:0] va0 = {dz[0][0], dn[0][0], dv[0][0]};
            wire [W0-1:0] vb0 = {dz[1][0], dn[1][0], dv[1][0]};
            wire [W0-1:0] vc0 = {dz[2][0], dn[2][0], dv[2][0]};
            wire [W0-1:0] vm0;
            (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
            tmr_voter #(.W(W0)) u_vot0 (.a(va0), .b(vb0), .c(vc0), .maj(vm0));
            assign vz[d][0] = vm0[Z_W+1 -: Z_W];
            assign vn[d][0] = vm0[1];
            assign vv[d][0] = vm0[0];
            assign vx[d][0] = X0;
            assign vy[d][0] = {XY_W{1'b0}};

            // ---- this domain's 12 iteration stages ----
            for (j = 0; j < ITER; j = j + 1) begin : gen_st
                cordic_sin_iter #(
                    .SHIFT(j), .XY_W(XY_W), .Z_W(Z_W), .ATAN(ATAN[j*Z_W +: Z_W])
                ) u_iter (
                    .clk(clk), .rst(rst), .ce(ce),
                    .x_in(vx[d][j]), .y_in(vy[d][j]), .z_in(vz[d][j]),
                    .neg_in(vn[d][j]), .valid_in(vv[d][j]),
                    .x_out(dx[d][j+1]), .y_out(dy[d][j+1]), .z_out(dz[d][j+1]),
                    .neg_out(dn[d][j+1]), .valid_out(dv[d][j+1]));
            end

            // ---- boundaries 1..ITER: one voter owned by this domain ----
            // Middle boundaries carry the full {x,y,z,neg,valid} bus.  At the
            // final boundary x and z have no downstream use, so only {y,neg,valid}
            // is instantiated; this is the explicit RTL equivalent of the normal
            // synthesis pruning required for the unused final x/z paths.
            for (j = 1; j <= ITER; j = j + 1) begin : gen_vot
                if (TRIM_VOTERS != 0 && j == 1) begin : gen_trim1
                    // TMR12-S routed retention at boundary 1: all bits except x8 and x17.
                    localparam integer WT = 56;
                    wire [WT-1:0] va = {dx[0][j][18], dx[0][j][16:9], dx[0][j][7:0], dy[0][j], dz[0][j], dn[0][j], dv[0][j]};
                    wire [WT-1:0] vb = {dx[1][j][18], dx[1][j][16:9], dx[1][j][7:0], dy[1][j], dz[1][j], dn[1][j], dv[1][j]};
                    wire [WT-1:0] vc = {dx[2][j][18], dx[2][j][16:9], dx[2][j][7:0], dy[2][j], dz[2][j], dn[2][j], dv[2][j]};
                    wire [WT-1:0] vm;
                    (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                    tmr_voter #(.W(WT)) u_vot (.a(va), .b(vb), .c(vc), .maj(vm));
                    wire [WT-1:0] vm_sel;
                    if (REGISTER_VOTERS != 0) begin : gen_vreg
                        (* shreg_extract = "no" *) (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                        reg [WT-1:0] vmr;
                        always @(posedge clk) begin
                            if (ce) vmr <= vm;
                        end
                        assign vm_sel = vmr;
                    end else begin : gen_vcomb
                        assign vm_sel = vm;
                    end
                    assign vx[d][j] = {vm_sel[55], 1'b0, vm_sel[54:47], 1'b0, vm_sel[46:39]};
                    assign vy[d][j] = vm_sel[38:20];
                    assign vz[d][j] = vm_sel[19:2];
                    assign vn[d][j] = vm_sel[1];
                    assign vv[d][j] = vm_sel[0];
                end else if (TRIM_VOTERS != 0 && j == 11) begin : gen_trim11
                    // TMR12-S routed retention at boundary 11:
                    // {x[18:11], y[18:0], z[17], neg, valid}.
                    localparam integer WT = 30;
                    wire [WT-1:0] va = {dx[0][j][18:11], dy[0][j], dz[0][j][17], dn[0][j], dv[0][j]};
                    wire [WT-1:0] vb = {dx[1][j][18:11], dy[1][j], dz[1][j][17], dn[1][j], dv[1][j]};
                    wire [WT-1:0] vc = {dx[2][j][18:11], dy[2][j], dz[2][j][17], dn[2][j], dv[2][j]};
                    wire [WT-1:0] vm;
                    (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                    tmr_voter #(.W(WT)) u_vot (.a(va), .b(vb), .c(vc), .maj(vm));
                    wire [WT-1:0] vm_sel;
                    if (REGISTER_VOTERS != 0) begin : gen_vreg
                        (* shreg_extract = "no" *) (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                        reg [WT-1:0] vmr;
                        always @(posedge clk) begin
                            if (ce) vmr <= vm;
                        end
                        assign vm_sel = vmr;
                    end else begin : gen_vcomb
                        assign vm_sel = vm;
                    end
                    assign vx[d][j] = {vm_sel[29:22], 11'b0};
                    assign vy[d][j] = vm_sel[21:3];
                    assign vz[d][j] = {vm_sel[2], 17'b0};
                    assign vn[d][j] = vm_sel[1];
                    assign vv[d][j] = vm_sel[0];
                end else if (j == ITER) begin : gen_final
                    // Untrimmed T/Tc keep {y,neg,valid}; Tc2 uses the TMR12-S routed
                    // retention {y[18:4],neg,valid} (17 bits).  x/z have no downstream use.
                    localparam integer WF = (TRIM_VOTERS != 0) ? (XY_W-4+2) : (XY_W+2);
                    wire [WF-1:0] va = (TRIM_VOTERS != 0) ? {dy[0][j][XY_W-1:4], dn[0][j], dv[0][j]} : {dy[0][j], dn[0][j], dv[0][j]};
                    wire [WF-1:0] vb = (TRIM_VOTERS != 0) ? {dy[1][j][XY_W-1:4], dn[1][j], dv[1][j]} : {dy[1][j], dn[1][j], dv[1][j]};
                    wire [WF-1:0] vc = (TRIM_VOTERS != 0) ? {dy[2][j][XY_W-1:4], dn[2][j], dv[2][j]} : {dy[2][j], dn[2][j], dv[2][j]};
                    wire [WF-1:0] vm;
                    (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                    tmr_voter #(.W(WF)) u_vot (.a(va), .b(vb), .c(vc), .maj(vm));
                    wire [WF-1:0] vm_sel;
                    if (REGISTER_VOTERS != 0) begin : gen_vreg
                        (* shreg_extract = "no" *) (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                        reg [WF-1:0] vmr;
                        always @(posedge clk) begin
                            if (ce) vmr <= vm;
                        end
                        assign vm_sel = vmr;
                    end else begin : gen_vcomb
                        assign vm_sel = vm;
                    end
                    if (TRIM_VOTERS != 0) begin : gen_trim_out
                        assign vy[d][j] = {vm_sel[WF-1:2], 4'b0};
                    end else begin : gen_full_out
                        assign vy[d][j] = vm_sel[WF-1:2];
                    end
                    assign vn[d][j] = vm_sel[1];
                    assign vv[d][j] = vm_sel[0];
                end else begin : gen_mid
                    wire [VW-1:0] va = {dx[0][j], dy[0][j], dz[0][j], dn[0][j], dv[0][j]};
                    wire [VW-1:0] vb = {dx[1][j], dy[1][j], dz[1][j], dn[1][j], dv[1][j]};
                    wire [VW-1:0] vc = {dx[2][j], dy[2][j], dz[2][j], dn[2][j], dv[2][j]};
                    wire [VW-1:0] vm;
                    (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                    tmr_voter #(.W(VW)) u_vot (.a(va), .b(vb), .c(vc), .maj(vm));

                    wire [VW-1:0] vm_sel;
                    if (REGISTER_VOTERS != 0) begin : gen_vreg
                        (* shreg_extract = "no" *) (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
                        reg [VW-1:0] vmr;
                        always @(posedge clk) begin
                            if (ce) vmr <= vm;
                        end
                        assign vm_sel = vmr;
                    end else begin : gen_vcomb
                        assign vm_sel = vm;
                    end

                    assign vx[d][j] = vm_sel[VW-1 -: XY_W];
                    assign vy[d][j] = vm_sel[VW-1-XY_W -: XY_W];
                    assign vz[d][j] = vm_sel[VW-1-2*XY_W -: Z_W];
                    assign vn[d][j] = vm_sel[1];
                    assign vv[d][j] = vm_sel[0];
                end
            end

            // ---- domain-local rounding, saturation and sign ----
            (* keep_hierarchy = "yes" *)
            cordic_tmr12_round #(.XY_W(XY_W), .OUT_W(OUT_W), .ROUND_SHIFT(ROUND_SHIFT)) u_round (
                .i_y(vy[d][ITER]), .i_neg(vn[d][ITER]), .i_valid(vv[d][ITER]), .o_cand(cand[d]));
        end
    endgenerate


    // ---- watch-only Tc2 observer ----
    // Observation points (task 20261126-tc-tc2d): 0 fold registers; 1..12 the
    // three domains' stage j-1 register outputs; 13 the three domain-local rounded
    // {o_sin,valid} candidates, valid at bit 0.  cordic_tmr_obs itself is unchanged.
    `include "cordic_tc2_obs_live.vh"
    localparam [14*58-1:0] OBS_LIVE = {TC2_LIVE_B13, TC2_LIVE_B12, TC2_LIVE_B11, TC2_LIVE_B10,
                                       TC2_LIVE_B9, TC2_LIVE_B8, TC2_LIVE_B7, TC2_LIVE_B6,
                                       TC2_LIVE_B5, TC2_LIVE_B4, TC2_LIVE_B3, TC2_LIVE_B2,
                                       TC2_LIVE_B1, TC2_LIVE_B0};
    wire [57:0] obs_bus [0:13][0:2];
    genvar od, oj;
    generate
        for (od = 0; od < 3; od = od + 1) begin : gen_obs_dom0
            assign obs_bus[0][od] = {{(58-(Z_W+2)){1'b0}}, dz[od][0], dn[od][0], dv[od][0]}
                                     & OBS_LIVE[0 +: 58];
            assign obs_bus[13][od] = {{(58-(OUT_W+1)){1'b0}}, cand[od]}
                                      & OBS_LIVE[13*58 +: 58];
        end
        for (oj = 1; oj <= ITER; oj = oj + 1) begin : gen_obs_bus
            for (od = 0; od < 3; od = od + 1) begin : gen_obs_dom
                assign obs_bus[oj][od] = {dx[od][oj], dy[od][oj], dz[od][oj], dn[od][oj], dv[od][oj]}
                                         & OBS_LIVE[oj*58 +: 58];
            end
        end
    endgenerate
    (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
    cordic_tmr_obs #(.LIVE_MASK(OBS_LIVE)) u_obs (
        .clk(clk), .ce(ce), .clr(obs_clr), .obs_bus(obs_bus),
        .flags(obs_flags), .dis_cycles(obs_dis), .obs_cycles(obs_obs));

    // ---- terminal shared voter and one retained output register ----
    wire [OUT_W:0] om;
    (* keep_hierarchy = "yes" *) (* dont_touch = "yes" *)
    tmr_voter #(.W(OUT_W+1)) u_vot_out (.a(cand[0]), .b(cand[1]), .c(cand[2]), .maj(om));

    reg signed [OUT_W-1:0] sin_q;
    (* shreg_extract = "no" *) reg valid_q;
    always @(posedge clk) begin
        if (ce) sin_q <= om[OUT_W:1];
    end
    always @(posedge clk) begin
        if (rst)     valid_q <= 1'b0;
        else if (ce) valid_q <= om[0];
    end
    assign o_valid = valid_q;
    assign o_sin   = sin_q;
endmodule

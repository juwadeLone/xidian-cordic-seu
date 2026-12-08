`timescale 1ns/1ps
// modes_board Stage 4B (SAIF power, paper Table II methodology): bench adapted from
// xidian-cordic-seu-export/scripts/campaigns/20261202-u12-power/tb_power.sv for the
// multi-mode DUTs (cordic_unprot_modes / cordic_tmr_modes / cordic_rsr_modes behind
// cseu_*_modes_top, MODE="HV").  The DUT is the u_dut cell of each routed checkpoint,
// written by `write_verilog -mode funcsim -cell u_dut` (module name read from
// power_modes.tcl's "PWR A netlist ... module <name>" line), so the instance is u_dut
// and the SAIF scope tb/u_dut maps onto the checkpoint's u_dut after
// `read_saif -strip_path tb`.
//
// Defines: KIND_UNP | KIND_TMR | KIND_RSR (exactly one), DUT_MOD (module name).
//   HAS_LOPT    the u_dut input lopt that opt_design added: lopt = ~rst; driven here as ~rst.
//   HAS_CLKREP  the u_dut input clk_repN_alias: the same clock one BUFG earlier; driven by clk.
// Parameters (xelab -generic, supplied by run_power_modes.sh for ANY mode):
//   NVEC        valid-domain vector count (vec_idx 0..NVEC-1)
//   ROM_N       vec_rom depth (= NVEC; the power bench indexes vectors directly)
//   DUAL_OUT    1 for CV/HR/HV (informational; ref tables carry q1=0 otherwise)
//   VEC_FILE    {x,y,z} 36-bit hex vector ROM (one 9-hex word per line)
//   REF12_FILE  reference table n_act=12 ("q0 q1" per line, NVEC lines)
//   REF13_FILE  reference table n_act=13 (RSR en=0 / unprotected compare)
//   STIM_KIND   1 = S1 pseudo-random (CR naming), 2 = S2 stepped
//   S2_STEP     stepped-stimulus row increment modulo NVEC (default 1; use 17
//               for the HR CR-alignment rerun of TASK_fix2)
// Plusargs: +warm=<cycles> +win=<cycles> +tail=<cycles>
//
// Timing: clock period 10 ns (100 MHz); the loop starts at the first negedge (10 ns), so bench step k acts at the
// posedge at 15 + 10 k ns.  rst = 1 for steps 0..9, i_valid = 1 from step 10 on, ce = 1 throughout.  The statistics
// window is steps K0 .. K0+win-1 with K0 = 10 + warm, i.e. the posedges inside simulation time
// [10*K0 + 10, 10*(K0+win) + 10] ns -- the xsim Tcl opens the SAIF at 10*(K0+1) ns and closes it after 10*win ns.
//
// Input stream (identical sample sequence for the three DUTs): a vector is handed over at a posedge where
// ce & i_valid & ready (ready = o_ready); the next vector is applied after that posedge.  The vector index
// selects vec_rom[idx] = {x[11:0], y[11:0], z[11:0]} of stim/hv/hv_vec_rom.hex.
//   S1 (STIM_KIND=1, pseudo-random, CR naming): idx = lfsr32() % NVEC, Fibonacci
//                               LFSR x^32+x^22+x^2+x^1+1, seed 32'h9E3779B9, advanced
//                               once per accepted sample.
//   S2 (STIM_KIND=2, stepped):  idx = (idx + S2_STEP) mod NVEC.  With the
//                               default S2_STEP=1 this is 0,1,2,...,NVEC-1,0,1,...
//                               (the original vector-table row-stepped stimulus).
//   (28,000-clock window after 2,000 warmup + 200 tail, same as the reference card.)
// RSR test ports are tied as in step A / board RSR_CFG: i_rsr_en 1, i_dwell 16, i_clear 0,
// i_force_mask 0, i_force_load 0.
//
// Function check (every output from reset on, in order): UNP, TMR -> ref12[vec];
// RSR -> ref[n_act][vec], n_act = 13 - popcount(o_mask) - o_roving at the output clock
// (12 and 13 have tables; any other n_act is an error).  RSR also: o_mask stays 0,
// o_alarm stays 0, and inside the window the roving pointer (o_pos while o_roving)
// reaches every position 0..11 (POS_SET) and goes end to end and back at least once.
// Outputs compared as {o_q1, o_q0} (24 bits) against {ref q1, ref q0}.
// Last line: PWRTB RESULT ok|FAIL ...
module tb;
`ifndef DUT_MOD
  `define DUT_MOD dut_net
`endif
    parameter integer NVEC       = 4096;      // valid-domain vectors (run script overrides)
    parameter integer ROM_N      = 4096;      // vec_rom depth (= NVEC for the power bench)
    parameter integer DUAL_OUT   = 0;         // 1 for CV/HR/HV
    parameter         VEC_FILE   = "vec_rom.hex";
    parameter         REF12_FILE = "ref_12.hex";
    parameter         REF13_FILE = "ref_13.hex";
    parameter integer STIM_KIND  = 1;         // 1 = S1 pseudo-random, 2 = S2 stepped
    parameter integer S2_STEP    = 1;         // stepped row increment modulo NVEC

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg         rst = 1'b1, ce = 1'b1, i_valid = 1'b0;
    reg  [11:0] i_x = 12'd0, i_y = 12'd0, i_z = 12'd0;
    wire        o_valid;
    wire [11:0] o_q0, o_q1;

`ifdef KIND_RSR
    wire        o_ready, o_roving, o_alarm, o_coll, o_mis;
    wire [12:0] o_mask;
    wire [3:0]  o_pos, o_cpos;
    wire [1:0]  o_alarm_why;
    `DUT_MOD u_dut (
        .clk(clk), .rst(rst), .ce(ce), .i_valid(i_valid),
        .i_x(i_x), .i_y(i_y), .i_z(i_z),
        .o_ready(o_ready), .o_valid(o_valid), .o_q0(o_q0), .o_q1(o_q1),
        .i_rsr_en(1'b1), .i_dwell(8'd16), .i_clear(1'b0), .i_force_mask(13'd0), .i_force_load(1'b0),
        .o_mask(o_mask), .o_pos(o_pos), .o_cpos(o_cpos), .o_roving(o_roving), .o_alarm(o_alarm),
        .o_alarm_why(o_alarm_why), .o_coll(o_coll), .o_mis(o_mis)
  `ifdef HAS_LOPT
        , .lopt(~rst)
  `endif
  `ifdef HAS_CLKREP
        , .clk_repN_alias(clk)
  `endif
        );
    localparam KIND = "rsr";
    // Roving positions with mask 0: positions_lin(0) of the RSR controller = every stage that has an
    // active stage above it, i.e. 0..11 (the top stage 12 is never taken off duty).  One end-to-end
    // pass = 0 -> 11 or 11 -> 0.
    localparam [3:0]  POS_HI  = 4'd11;
    localparam [12:0] POS_SET = 13'h0FFF;
`else
    // o_ready is `assign o_ready = 1'b1` in cordic_unprot_modes / cordic_tmr_modes and
    // write_verilog -mode funcsim drops the constant driver, leaving the port z; tie it
    // locally exactly like the reference tb_power.sv does for UNP/TC2.
    wire o_ready = 1'b1;
    `DUT_MOD u_dut (
        .clk(clk), .rst(rst), .ce(ce), .i_valid(i_valid),
        .i_x(i_x), .i_y(i_y), .i_z(i_z),
        .o_valid(o_valid), .o_q0(o_q0), .o_q1(o_q1)
  `ifdef HAS_LOPT
        , .lopt(~rst)
  `endif
  `ifdef HAS_CLKREP
        , .clk_repN_alias(clk)
  `endif
        );
  `ifdef KIND_TMR
    localparam KIND = "tmr";
  `else
    localparam KIND = "unp";
  `endif
`endif

    // vec_rom: NVEC x 36b {x[11:0], y[11:0], z[11:0]} from VEC_FILE
    reg [35:0] vec_rom [0:ROM_N-1];
    // ref tables: $readmemh fills one 12-bit word per whitespace token:
    //   DUAL_OUT==1 -> line "q0 q1" occupies ref[2*v] (q0) and ref[2*v+1] (q1)
    //   DUAL_OUT==0 -> line "q0"    occupies ref[v] (q0); o_q1 floats z in funcsim
    localparam integer NREF = DUAL_OUT ? (2 * NVEC) : NVEC;
    reg [11:0] ref12 [0:NREF-1];
    reg [11:0] ref13 [0:NREF-1];
    reg [15:0] fifo  [0:131071];   // vec_idx of each handed-over sample, in order
    integer wr = 0, rd = 0;

    integer stimkind, warm, win, tail, k0, k1, k;
    reg [31:0] lfsr;
    integer    v_idx;

    function [31:0] lfsr32(input [31:0] s);
        integer i;
        reg [31:0] t;
        begin
            t = s;
            for (i = 0; i < 32; i = i + 1)
                t = {t[30:0], t[31] ^ t[21] ^ t[1] ^ t[0]};
            lfsr32 = t;
        end
    endfunction

    function integer popc13(input [12:0] v);
        integer i, s;
        begin
            s = 0;
            for (i = 0; i < 13; i = i + 1) s = s + v[i];
            popc13 = s;
        end
    endfunction

    // counters: whole run (from reset release) and window
    integer launched_all = 0, out_all = 0, err_all = 0;
    integer launched_win = 0, out_win = 0, err_win = 0, notready_win = 0;
    integer nact_other = 0, mask_cyc = 0, alarm_cyc = 0, coll_cyc = 0, mis_cyc = 0;
    integer roving_win = 0, pos_moves_win = 0, extremes = 0;
    reg [12:0] pos_seen;
    reg [3:0]  last_pos;
    reg        have_pos;
    integer    last_ext;          // -1 none, 0 bottom (pos 0), 1 top (pos POS_HI = 11)
    integer    n_act;
    reg [23:0] exp_v, got_v;
    integer    vec;
    reg        rdy, in_win;

    initial begin
        stimkind = STIM_KIND;
        if (!$value$plusargs("warm=%d", warm)) warm = 2000;
        if (!$value$plusargs("win=%d", win))   win  = 28000;
        if (!$value$plusargs("tail=%d", tail)) tail = 200;
        $readmemh(VEC_FILE, vec_rom);
        $readmemh(REF12_FILE, ref12);
        $readmemh(REF13_FILE, ref13);
        k0 = 10 + warm;
        k1 = k0 + win;
        pos_seen = 13'd0; have_pos = 1'b0; last_pos = 4'd0; last_ext = -1;
        lfsr = 32'h9E3779B9;
        v_idx = (stimkind == 1) ? (lfsr32(lfsr) % NVEC) : 0;
        if (stimkind == 1) lfsr = lfsr32(lfsr);
        $display("PWRTB start kind %0s stimkind %0d warm %0d win %0d tail %0d window_ns %0d %0d vec0 %03h/%03h/%03h",
                 KIND, stimkind, warm, win, tail, 10 * k0 + 10, 10 * k1 + 10,
                 vec_rom[v_idx][35:24], vec_rom[v_idx][23:12], vec_rom[v_idx][11:0]);

        for (k = 0; k < k1 + tail; k = k + 1) begin
            // negedge before posedge k: apply inputs, then sample ready
            @(negedge clk);
            rst     = (k < 10);
            i_valid = (k >= 10);
            i_x = vec_rom[v_idx][35:24];
            i_y = vec_rom[v_idx][23:12];
            i_z = vec_rom[v_idx][11:0];
            #1;
            rdy    = o_ready;
            in_win = (k >= k0) && (k < k1);
            @(posedge clk);
            // hand-over at this posedge
            if (ce && i_valid && rdy && !rst) begin
                fifo[wr] = v_idx;
                wr = wr + 1;
                launched_all = launched_all + 1;
                if (in_win) launched_win = launched_win + 1;
                if (stimkind == 1) begin
                    lfsr = lfsr32(lfsr);
                    v_idx = lfsr % NVEC;
                end else begin
                    v_idx = (v_idx + S2_STEP) % NVEC;
                end
            end
            if (in_win && !rdy) notready_win = notready_win + 1;
            #1;
            // outputs after this posedge
            if (o_valid && !rst) begin
                if (rd >= wr) begin
                    err_all = err_all + 1;
                    if (err_all <= 8) $display("PWRTB ERR k %0d output without a pending sample", k);
                    exp_v = 24'hxxxxxx;
                end else begin
                    vec = fifo[rd];
`ifdef KIND_RSR
                    n_act = 13 - popc13(o_mask) - (o_roving ? 1 : 0);
                    if (n_act == 12) begin
                        exp_v = DUAL_OUT ? {ref12[2*vec+1], ref12[2*vec]} : {12'h000, ref12[vec]};
                    end else if (n_act == 13) begin
                        exp_v = DUAL_OUT ? {ref13[2*vec+1], ref13[2*vec]} : {12'h000, ref13[vec]};
                    end else begin
                        exp_v = 24'hxxxxxx; nact_other = nact_other + 1;
                    end
`else
                    exp_v = DUAL_OUT ? {ref12[2*vec+1], ref12[2*vec]} : {12'h000, ref12[vec]};
`endif
                    rd = rd + 1;
                end
                got_v = DUAL_OUT ? {o_q1, o_q0} : {12'h000, o_q0};
                out_all = out_all + 1;
                if (in_win) out_win = out_win + 1;
                if (got_v !== exp_v) begin
                    err_all = err_all + 1;
                    if (in_win) err_win = err_win + 1;
                    if (err_all <= 8) $display("PWRTB ERR k %0d vec %0d got %06h exp %06h", k, vec, got_v, exp_v);
                end
            end
`ifdef KIND_RSR
            if (!rst) begin
                if (o_mask !== 13'd0) mask_cyc = mask_cyc + 1;
                if (o_alarm !== 1'b0) alarm_cyc = alarm_cyc + 1;
                if (o_coll === 1'b1) coll_cyc = coll_cyc + 1;
                if (o_mis === 1'b1)  mis_cyc = mis_cyc + 1;
            end
            if (in_win && o_roving === 1'b1) begin
                roving_win = roving_win + 1;
                if (o_pos < 4'd13) pos_seen[o_pos] = 1'b1;
                if (have_pos && o_pos != last_pos) pos_moves_win = pos_moves_win + 1;
                last_pos = o_pos; have_pos = 1'b1;
                if (o_pos == 4'd0 && last_ext != 0) begin
                    if (last_ext == 1) extremes = extremes + 1;
                    last_ext = 0;
                end else if (o_pos == POS_HI && last_ext != 1) begin
                    if (last_ext == 0) extremes = extremes + 1;
                    last_ext = 1;
                end
            end
`endif
        end

        // verdict
        begin : verdict
            reg ok;
            // every handed-over sample must come out (at most one pipeline depth still pending at the end), and
            // inside the window the outputs keep pace with the inputs
            ok = (err_all == 0) && (out_win > 0) && (launched_win > 0)
                 && ((wr - rd) <= 16) && (out_win >= launched_win - 16);
`ifndef KIND_RSR
            ok = ok && (launched_win == win);
`endif
`ifdef KIND_RSR
            // extremes counts end-to-end traversals inside the window; 2 = there and back again
            ok = ok && (mask_cyc == 0) && (alarm_cyc == 0) && (nact_other == 0)
                    && (pos_seen == POS_SET) && (extremes >= 2);
            $display("PWRTB rsr roving_win %0d pos_seen %04h pos_moves_win %0d end_to_end %0d mask_cyc %0d alarm_cyc %0d nact_other %0d coll_cyc %0d mis_cyc %0d notready_win %0d",
                     roving_win, pos_seen, pos_moves_win, extremes, mask_cyc, alarm_cyc, nact_other, coll_cyc, mis_cyc, notready_win);
`endif
            $display("PWRTB counts kind %0s stimkind %0d launched_all %0d outputs_all %0d errors_all %0d launched_win %0d outputs_win %0d errors_win %0d notready_win %0d pending_end %0d",
                     KIND, stimkind, launched_all, out_all, err_all, launched_win, out_win, err_win, notready_win, wr - rd);
            $display("PWRTB RESULT %0s kind %0s stimkind %0d", ok ? "ok" : "FAIL", KIND, stimkind);
        end
        $finish;
    end
endmodule

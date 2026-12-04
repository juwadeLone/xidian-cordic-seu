`timescale 1ns/1ps
// Task 20261202-u12-power (unprotected 12-stage baseline, scheme docs/protection_prestudy/12级无防护基线方案_v0.md
// section 6): the bench of task 20261201-lab-power-v4tc2 (scheme docs/protection_prestudy/功耗核验方案_v0.md, step B)
// with one kind added, KIND_UNP12 (cordic_sin_u12, judged against ref12; ports as KIND_UNP).  Everything else is
// unchanged; this task runs KIND_UNP12 only.
// Original scope: one test bench for the three DUTs (unprotected C1, TMR12-Tc2, RSR v4P v4).  The DUT is the u_dut cell of
// each routed full-board checkpoint, written by `write_verilog -mode funcsim -cell u_dut` (module name read from
// power.tcl's "PWR A netlist ... module <name>" line), so the instance is called u_dut and the SAIF scope tb/u_dut
// maps onto the checkpoint's u_dut after `read_saif -strip_path tb`.  The same bench also takes the RTL modules
// (local check of the bench only).
//
// Defines: KIND_UNP | KIND_UNP12 | KIND_TC2 | KIND_RSR (exactly one), DUT_MOD (module name; default dut_net).
//   HAS_LOPT    (netlist of unp / rsr; unp12 when this task's pin query finds it) the u_dut input lopt that opt_design added: lopt = por_cnt_reg[15]/Q, from
//               which the harness makes rst through a LUT1 inverter, so lopt == ~rst; driven here as ~rst.
//   HAS_CLKREP  (netlist of tc2) the u_dut input clk_repN_alias: the same clock as clk one BUFG earlier, clocking 2
//               flip-flops; driven here by clk.
//   (pin query 20261201-lab-power-pinq run2, lab 5fa47b1f.)  Neither is defined for the RTL.
// Plusargs: +seq=1|2 (S1 LFSR codes, S2 fixed step), +warm=<cycles> +win=<cycles> +tail=<cycles>,
//           +ref12=<file> +ref13=<file> (12-bit hex tables, one line per phase code).
//
// Timing: clock period 10 ns (100 MHz); the loop starts at the first negedge (10 ns), so bench step k acts at the
// posedge at 15 + 10 k ns.  rst = 1 for steps 0..9, i_valid = 1 from step 10 on, ce = 1 throughout.  The statistics
// window is steps K0 .. K0+win-1 with K0 = 10 + warm, i.e. the posedges inside simulation time
// [10*K0 + 10, 10*(K0+win) + 10] ns -- the xsim Tcl opens the SAIF at 10*(K0+1) ns and closes it after 10*win ns.
//
// Input stream (identical sample sequence for the three DUTs): a sample is handed over at a posedge where
// ce & i_valid & ready (ready = o_ready for RSR, 1 otherwise); the next sample is applied after that posedge.
//   S1: 16-bit Fibonacci LFSR x^16+x^14+x^13+x^11+1, seed 16'hACE1, advanced 16 steps per sample, code = lfsr[11:0].
//   S2: code(0) = 0, code(n+1) = code(n) + 17 mod 4096.
// RSR test ports are tied as in step A / board RSR_CFG: i_rsr_en 1, i_dwell 16, i_clear 0, i_force_mask 0,
// i_force_load 0.
//
// Function check (every output from reset on, in order): UNP -> ref13[code]; UNP12, TC2 -> ref12[code];
// RSR -> ref[n_act][code], n_act = 13 - popcount(o_mask) - o_roving at the output clock (only 12 and 13 have a table
// here; any other n_act is an error).  RSR also: o_mask stays 0, o_alarm stays 0, and inside the window the pointer
// (o_pos while o_roving) reaches every roving position 0..11 (see POS_SET) and goes end to end and back at least once.
// Last line: PWRTB RESULT ok|FAIL ...
module tb;
`ifndef DUT_MOD
  `define DUT_MOD dut_net
`endif
    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg         rst = 1'b1, ce = 1'b1, i_valid = 1'b0;
    reg  [11:0] i_phase = 12'd0;
    wire        o_valid;
    wire signed [11:0] o_sin;

`ifdef KIND_RSR
    wire        o_ready, o_roving, o_alarm, o_coll, o_mis;
    wire [12:0] o_mask;
    wire [3:0]  o_pos, o_cpos;
    wire [1:0]  o_alarm_why;
    `DUT_MOD u_dut (
        .clk(clk), .rst(rst), .ce(ce), .i_valid(i_valid), .i_phase(i_phase),
        .o_ready(o_ready), .o_valid(o_valid), .o_sin(o_sin),
        .i_rsr_en(1'b1), .i_dwell(8'd16), .i_clear(1'b0), .i_force_mask(13'd0), .i_force_load(1'b0),
        .o_mask(o_mask), .o_pos(o_pos), .o_cpos(o_cpos), .o_roving(o_roving), .o_alarm(o_alarm),
        .o_alarm_why(o_alarm_why), .o_coll(o_coll), .o_mis(o_mis)
  `ifdef HAS_LOPT
        , .lopt(~rst)
  `endif
        );
    localparam KIND = "rsr";
    // Roving positions with mask 0: positions_lin(0) in rsr_v4p_v4_ctrl = every stage that has an active stage
    // above it, i.e. 0..11 (the top stage 12 is never taken off duty).  One end-to-end pass = 0 -> 11 or 11 -> 0.
    localparam [3:0]  POS_HI  = 4'd11;
    localparam [12:0] POS_SET = 13'h0FFF;
`else
    wire o_ready = 1'b1;
    `DUT_MOD u_dut (
        .clk(clk), .rst(rst), .ce(ce), .i_valid(i_valid), .i_phase(i_phase),
        .o_valid(o_valid), .o_sin(o_sin)
  `ifdef HAS_LOPT
        , .lopt(~rst)
  `endif
  `ifdef HAS_CLKREP
        , .clk_repN_alias(clk)
  `endif
        );
  `ifdef KIND_TC2
    localparam KIND = "tc2";
  `elsif KIND_UNP12
    localparam KIND = "unp12";
  `else
    localparam KIND = "unp";
  `endif
`endif

    reg [11:0] ref12 [0:4095];
    reg [11:0] ref13 [0:4095];
    reg [11:0] fifo  [0:131071];
    integer wr = 0, rd = 0;

    integer seq, warm, win, tail, k0, k1, k;
    reg [1023:0] f12, f13;
    reg [15:0] lfsr;
    reg [11:0] code;

    function [15:0] lfsr16(input [15:0] s);
        integer i;
        reg [15:0] t;
        begin
            t = s;
            for (i = 0; i < 16; i = i + 1)
                t = {t[14:0], t[15] ^ t[13] ^ t[12] ^ t[10]};
            lfsr16 = t;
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
    reg [11:0] exp_v, got_v;
    reg        rdy, in_win;

    initial begin
        if (!$value$plusargs("seq=%d", seq))   seq  = 1;
        if (!$value$plusargs("warm=%d", warm)) warm = 2000;
        if (!$value$plusargs("win=%d", win))   win  = 28000;
        if (!$value$plusargs("tail=%d", tail)) tail = 200;
        if (!$value$plusargs("ref12=%s", f12)) begin $display("PWRTB RESULT FAIL no +ref12"); $finish; end
        if (!$value$plusargs("ref13=%s", f13)) begin $display("PWRTB RESULT FAIL no +ref13"); $finish; end
        $readmemh(f12, ref12);
        $readmemh(f13, ref13);
        k0 = 10 + warm;
        k1 = k0 + win;
        pos_seen = 13'd0; have_pos = 1'b0; last_pos = 4'd0; last_ext = -1;
        lfsr = 16'hACE1;
        code = (seq == 1) ? lfsr16(lfsr) : 12'd0;
        if (seq == 1) lfsr = lfsr16(lfsr);
        $display("PWRTB start kind %0s seq %0d warm %0d win %0d tail %0d window_ns %0d %0d",
                 KIND, seq, warm, win, tail, 10 * k0 + 10, 10 * k1 + 10);

        for (k = 0; k < k1 + tail; k = k + 1) begin
            // negedge before posedge k: apply inputs, then sample ready
            @(negedge clk);
            rst     = (k < 10);
            i_valid = (k >= 10);
            i_phase = code;
            #1;
            rdy    = o_ready;
            in_win = (k >= k0) && (k < k1);
            @(posedge clk);
            // hand-over at this posedge
            if (ce && i_valid && rdy && !rst) begin
                fifo[wr] = code;
                wr = wr + 1;
                launched_all = launched_all + 1;
                if (in_win) launched_win = launched_win + 1;
                if (seq == 1) begin
                    lfsr = lfsr16(lfsr);
                    code = lfsr[11:0];
                end else begin
                    code = code + 12'd17;
                end
            end
            if (in_win && !rdy) notready_win = notready_win + 1;
            #1;
            // outputs after this posedge
            if (o_valid && !rst) begin
                if (rd >= wr) begin
                    err_all = err_all + 1;
                    if (err_all <= 8) $display("PWRTB ERR k %0d output without a pending sample", k);
                    exp_v = 12'hxxx;
                end else begin
`ifdef KIND_RSR
                    n_act = 13 - popc13(o_mask) - (o_roving ? 1 : 0);
                    if (n_act == 12)      exp_v = ref12[fifo[rd]];
                    else if (n_act == 13) exp_v = ref13[fifo[rd]];
                    else begin exp_v = 12'hxxx; nact_other = nact_other + 1; end
`elsif KIND_TC2
                    exp_v = ref12[fifo[rd]];
`elsif KIND_UNP12
                    exp_v = ref12[fifo[rd]];
`else
                    exp_v = ref13[fifo[rd]];
`endif
                    rd = rd + 1;
                end
                got_v = o_sin;
                out_all = out_all + 1;
                if (in_win) out_win = out_win + 1;
                if (got_v !== exp_v) begin
                    err_all = err_all + 1;
                    if (in_win) err_win = err_win + 1;
                    if (err_all <= 8) $display("PWRTB ERR k %0d code %03h got %03h exp %03h", k, fifo[rd - 1], got_v, exp_v);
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
                if (o_pos <= 4'd12) pos_seen[o_pos] = 1'b1;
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
            // inside the window the outputs keep pace with the inputs; UNP/TC2 never stall (ready tied to 1)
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
            $display("PWRTB counts kind %0s seq %0d launched_all %0d outputs_all %0d errors_all %0d launched_win %0d outputs_win %0d errors_win %0d notready_win %0d pending_end %0d",
                     KIND, seq, launched_all, out_all, err_all, launched_win, out_win, err_win, notready_win, wr - rd);
            $display("PWRTB RESULT %0s kind %0s seq %0d", ok ? "ok" : "FAIL", KIND, seq);
        end
        $finish;
    end
endmodule

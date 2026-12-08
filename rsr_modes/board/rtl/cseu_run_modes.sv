`timescale 1ns/1ps
// Run controller of the multi-mode board harness (modes_board task).  Derived from
// rtl/harness_rsr/cseu_run_rsr.sv (frozen; not modified).  Differences:
//   - stimulus slots are indices into an on-chip vector ROM of ROM_DEPTH x 36-bit
//     vectors ({x[11:0], y[11:0], z[11:0]}); the 16-bit stim_mem word is the vec_idx
//     itself and the all-ones value 16'hFFFF is the "bubble" sentinel (never a
//     valid index: ROM_DEPTH <= 49,152 < 65,535), so a slot may be a "bubble"
//     that never launches; ROM_AW=16 covers the LR image (49,152 vectors);
//   - two-stage prefetch (stim_mem -> vec_rom) feeds an 8-entry register FIFO;
//     the DUT is offered the FIFO head every ce clock (FWFT), so the run no
//     longer waits one clock per slot on the BRAM read path;
//   - the DUT interface carries {x, y, z} in and {q0, q1} out (dual-output
//     modes); USE_READY=1 gives the RSR kernel's o_ready backpressure;
//   - output words are {stamp_now[7:0], q1, q0} (32 b) with the same CRC-32;
//   - no golden table and no latency check: correctness against the reference
//     tables is checked on the host; summary keeps the 37-byte layout of
//     cseu_run (mismatch / lat_err stay 0).
// Everything else (command/summary/RAM interfaces) is identical to cseu_run_rsr
// so cseu_cmd.sv / cseu_cmd_tmrd.sv / cseu_cmd_rsr_v32.sv / cseu_udp_tx.sv are
// reused unmodified.
module cseu_run_modes #(
    parameter integer STIM_AW      = 16,
    parameter integer OUT_AW       = 16,
    parameter         USE_READY    = 0,             // 1: honor dut_o_ready (RSR)
    parameter         VEC_ROM_FILE = "vec_rom.hex",
    parameter integer ROM_AW       = 15,
    parameter integer ROM_DEPTH    = 32768
) (
    input  wire                clk,
    input  wire                rst,
    // command
    input  wire                start,
    input  wire [STIM_AW-1:0]  start_addr,
    input  wire [15:0]         count,
    input  wire [OUT_AW-1:0]   out_base,
    input  wire [7:0]          m,             // ce period in clocks, >= 1
    input  wire [15:0]         drain,
    output reg                 busy,
    output reg                 done,          // one-clock pulse
    // stimulus RAM read port (owned by this module while busy)
    output wire [STIM_AW-1:0]  stim_addr,
    input  wire [15:0]         stim_dout,     // vec_idx, or 16'hFFFF bubble sentinel
    // output RAM write port
    output reg                 out_we,
    output reg  [OUT_AW-1:0]   out_addr,
    output reg  [31:0]         out_din,
    // DUT
    output wire                dut_ce,
    output wire                dut_valid,
    output wire [11:0]         dut_x,
    output wire [11:0]         dut_y,
    output wire [11:0]         dut_z,
    input  wire                dut_o_ready,   // USE_READY=1: 0 = enabled clock does not accept
    input  wire                dut_o_valid,
    input  wire [11:0]         dut_o_q0,
    input  wire [11:0]         dut_o_q1,
    // summary of the last run (same layout as cseu_run)
    output reg  [31:0]         s_n_in,
    output reg  [31:0]         s_n_out,
    output reg  [31:0]         s_mismatch,
    output reg  [31:0]         s_lat_err,
    output reg  [31:0]         s_underflow,
    output reg  [31:0]         s_ce_count,
    output reg  [31:0]         s_clk_count,
    output reg  [31:0]         s_crc,
    output reg                 s_fifo_ovf,
    output reg                 s_out_ovf,
    output reg  [OUT_AW:0]     s_out_words
);
    localparam integer FD = 6;                 // pairing FIFO depth 64 (> pipeline latency)

    function [31:0] crc32_word(input [31:0] crc, input [31:0] d);
        integer i;
        reg [31:0] c;
        begin
            c = crc;
            for (i = 0; i < 32; i = i + 1)
                c = (c[0] ^ d[i]) ? ((c >> 1) ^ 32'hEDB88320) : (c >> 1);
            crc32_word = c;
        end
    endfunction

    // ---- on-chip vector ROM: ROM_DEPTH x 36 b {x[11:0], y[11:0], z[11:0]} ----
    // Bubble sentinel: stim word 16'hFFFF never launches; any other word is a
    // vec_idx into the ROM (ROM_AW=15 -> 32K, ROM_AW=16 -> 49,152 for LR).
    localparam [15:0] BUBBLE_SENTINEL = 16'hFFFF;
    (* ram_style = "block" *) reg [35:0] vec_rom [0:ROM_DEPTH-1];
    initial $readmemh(VEC_ROM_FILE, vec_rom);

    localparam [1:0] R_IDLE = 2'd0, R_PRIME = 2'd1, R_RUN = 2'd2, R_DONE = 2'd3;
    reg [1:0]          state;
    reg [7:0]          m_q;
    reg [7:0]          cnt;
    // fetch side: stim_mem slot -> vec_rom vector -> FIFO
    reg [STIM_AW-1:0]  f_addr;
    reg [16:0]         f_left;                // stimulus slots still to fetch
    reg                p1_v, p2_v;            // in-flight marks (stim_dout / vec_dout stages)
    reg                p2_slot_valid;
    reg [35:0]         vec_dout;
    reg [3:0]          q_wr, q_rd;
    reg [16:0]         left;                  // stimulus slots still to play
    reg [16:0]         drain_left;
    reg [31:0]         ce_count;

    // ---- 8-entry FWFT FIFO of {slot_valid, x, y, z} ----
    reg [36:0]         q_mem [0:7];
    wire [3:0]         q_cnt     = q_wr - q_rd;
    wire [3:0]         in_flight = {3'd0, p1_v} + {3'd0, p2_v};
    wire [36:0]        q_head    = q_mem[q_rd[2:0]];
    wire               head_v    = q_head[36];
    wire               issue_fetch = (state == R_PRIME || state == R_RUN) &&
                                     (f_left != 17'd0) && ((q_cnt + in_flight) < 4'd7);
    assign stim_addr = f_addr;

    wire running = (state == R_RUN);
    wire ce      = running && (cnt == 8'd0);
    wire in_stim = (left != 17'd0);
    wire rdy     = USE_READY ? dut_o_ready : 1'b1;
    // a not-ready enabled clock does not consume the head slot (only a valid slot can be
    // blocked; a bubble slot never launches, so it is consumed anyway)
    wire slot_adv = ce && in_stim && (rdy || !head_v);
    assign dut_ce    = ce;
    assign dut_valid = running && in_stim && head_v;
    assign dut_x     = q_head[35:24];
    assign dut_y     = q_head[23:12];
    assign dut_z     = q_head[11:0];

    // pairing FIFO (underflow detection only; no golden compare in this harness)
    reg [FD:0] f_wr, f_rd;
    wire       f_empty = (f_wr == f_rd);
    wire       f_full  = (f_wr - f_rd) == (1 << FD);

    wire [31:0] stamp_now = ce_count + 32'd1;   // count after this ce clock (same convention as cseu_run)

    always @(posedge clk) begin
        done   <= 1'b0;
        out_we <= 1'b0;
        if (rst) begin
            state <= R_IDLE; busy <= 1'b0; cnt <= 8'd0;
            f_wr <= 0; f_rd <= 0;
            f_addr <= 0; f_left <= 0; p1_v <= 1'b0; p2_v <= 1'b0;
            q_wr <= 0; q_rd <= 0; left <= 0; drain_left <= 0;
        end else begin
            // ---- 2-stage prefetch: stim_mem word -> vec_rom vector -> FIFO ----
            p2_v          <= p1_v;
            p2_slot_valid <= (stim_dout != BUBBLE_SENTINEL);
            vec_dout      <= vec_rom[(stim_dout != BUBBLE_SENTINEL) ? stim_dout[ROM_AW-1:0]
                                                                     : {ROM_AW{1'b0}}];
            if (issue_fetch) begin
                f_addr <= f_addr + 1'b1;
                f_left <= f_left - 17'd1;
                p1_v   <= 1'b1;
            end else begin
                p1_v   <= 1'b0;
            end
            if (p2_v) begin
                q_mem[q_wr[2:0]] <= {p2_slot_valid, vec_dout};
                q_wr <= q_wr + 4'd1;
            end
            case (state)
                R_IDLE: if (start) begin
                    busy <= 1'b1;
                    m_q <= (m == 8'd0) ? 8'd1 : m;
                    f_addr <= start_addr;
                    f_left <= {1'b0, count};
                    p1_v <= 1'b0; p2_v <= 1'b0; q_wr <= 0; q_rd <= 0;
                    left <= {1'b0, count};
                    drain_left <= {1'b0, drain};
                    out_addr <= out_base;
                    ce_count <= 32'd0;
                    f_wr <= 0; f_rd <= 0;
                    s_n_in <= 0; s_n_out <= 0; s_mismatch <= 0; s_lat_err <= 0; s_underflow <= 0;
                    s_clk_count <= 0; s_crc <= 32'hFFFFFFFF; s_fifo_ovf <= 1'b0; s_out_ovf <= 1'b0;
                    s_out_words <= 0;
                    state <= R_PRIME;
                end
                R_PRIME: begin
                    // wait until the FIFO holds >= 2 slots, or every fetch has landed
                    if ((q_cnt >= 4'd2) || (f_left == 17'd0 && !p1_v && !p2_v)) begin
                        cnt <= 8'd0;
                        state <= R_RUN;
                    end
                end
                R_RUN: begin
                    s_clk_count <= s_clk_count + 1;
                    cnt <= (cnt + 8'd1 == m_q) ? 8'd0 : cnt + 8'd1;
                    if (ce) begin
                        ce_count <= stamp_now;
                        if (slot_adv) begin
                            q_rd <= q_rd + 4'd1;
                            left <= left - 17'd1;
                        end else if (drain_left != 0 && !in_stim) begin
                            drain_left <= drain_left - 17'd1;
                        end
                        // count accepted launches only: a not-ready clock re-offers the same
                        // head, so dut_valid alone would count it twice (model k = accepted)
                        if (dut_valid && rdy) begin
                            s_n_in <= s_n_in + 1;
                            if (f_full) s_fifo_ovf <= 1'b1;
                            else f_wr <= f_wr + 1'b1;
                        end
                        if (dut_o_valid) begin
                            s_n_out <= s_n_out + 1;
                            if (s_out_words[OUT_AW]) s_out_ovf <= 1'b1;
                            else begin
                                out_we  <= 1'b1;
                                out_din <= {stamp_now[7:0], dut_o_q1, dut_o_q0};
                                s_crc   <= crc32_word(s_crc, {stamp_now[7:0], dut_o_q1, dut_o_q0});
                                s_out_words <= s_out_words + 1'b1;
                            end
                            if (f_empty) s_underflow <= s_underflow + 1;
                            else f_rd <= f_rd + 1'b1;
                        end
                        if (!in_stim && drain_left == 0) state <= R_DONE;
                    end
                    if (out_we) out_addr <= out_addr + 1'b1;
                end
                R_DONE: begin
                    if (out_we) out_addr <= out_addr + 1'b1;
                    s_ce_count <= ce_count;
                    s_crc <= ~s_crc;
                    busy <= 1'b0;
                    done <= 1'b1;
                    state <= R_IDLE;
                end
            endcase
        end
    end
endmodule

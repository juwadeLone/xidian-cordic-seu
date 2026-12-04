`timescale 1ns/1ps
// Run controller of the RSR injection harness (design note docs/protection_prestudy/RSR工程方案_v0.md
// §6.2).  Derived from rtl/harness/cseu_run.sv (frozen; not modified).  Differences:
//   - responds to the DUT's o_ready: a ce clock with o_ready = 0 does not consume the current
//     stimulus slot (the slot is offered again on the next ce clock), matching rsr_ref.py's hold;
//   - no golden table and no latency check: outputs are recorded as {stamp, sin} words with the
//     same CRC-32 as before; correctness against the reference tables is checked on the host;
//   - summary keeps the 37-byte layout of cseu_run (mismatch / lat_err stay 0).
// Everything else (stimulus RAM read, output RAM write, pairing FIFO for underflow) is unchanged.
module cseu_run_rsr #(
    parameter integer STIM_AW  = 16,
    parameter integer OUT_AW   = 16,
    parameter         GOLDEN_FILE = ""             // kept for port compatibility; unused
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
    input  wire [15:0]         stim_dout,
    // output RAM write port
    output reg                 out_we,
    output reg  [OUT_AW-1:0]   out_addr,
    output reg  [31:0]         out_din,
    // DUT
    output wire                dut_ce,
    output wire                dut_valid,
    output wire [11:0]         dut_phase,
    input  wire                dut_o_ready,   // RSR: 0 = this enabled clock does not accept a sample
    input  wire                dut_o_valid,
    input  wire signed [11:0]  dut_o_sin,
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

    localparam [1:0] R_IDLE = 2'd0, R_PRIME = 2'd1, R_RUN = 2'd2, R_DONE = 2'd3;
    reg [1:0]          state;
    reg [7:0]          m_q;
    reg [7:0]          cnt;
    reg [STIM_AW-1:0]  slot;
    reg [16:0]         left;                    // stimulus slots still to play
    reg [16:0]         drain_left;
    reg [31:0]         ce_count;

    wire running = (state == R_RUN);
    wire ce      = running && (cnt == 8'd0);
    wire in_stim = (left != 17'd0);
    // a not-ready enabled clock does not consume the slot (only a valid slot can be blocked;
    // a bubble slot never launches, so it is consumed anyway)
    wire slot_adv = ce && in_stim && (dut_o_ready || !stim_dout[12]);
    assign dut_ce    = ce;
    assign dut_valid = running && in_stim && stim_dout[12];
    assign dut_phase = stim_dout[11:0];
    // address: the slot to present on the next clock; advances on a consuming ce clock
    assign stim_addr = slot_adv ? slot + 1'b1 : slot;

    // pairing FIFO (underflow detection only; no golden compare in the RSR harness)
    reg [11:0] f_phase [0:(1<<FD)-1];
    reg [31:0] f_stamp [0:(1<<FD)-1];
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
        end else begin
            case (state)
                R_IDLE: if (start) begin
                    busy <= 1'b1;
                    m_q <= (m == 8'd0) ? 8'd1 : m;
                    slot <= start_addr;
                    left <= {1'b0, count};
                    drain_left <= {1'b0, drain};
                    out_addr <= out_base;
                    ce_count <= 32'd0;
                    f_wr <= 0; f_rd <= 0;
                    s_n_in <= 0; s_n_out <= 0; s_mismatch <= 0; s_lat_err <= 0; s_underflow <= 0;
                    s_clk_count <= 0; s_crc <= 32'hFFFFFFFF; s_fifo_ovf <= 1'b0; s_out_ovf <= 1'b0;
                    s_out_words <= 0;
                    state <= R_PRIME;                        // one clock for stim[start] to appear
                end
                R_PRIME: begin
                    cnt <= 8'd0;
                    state <= R_RUN;
                end
                R_RUN: begin
                    s_clk_count <= s_clk_count + 1;
                    cnt <= (cnt + 8'd1 == m_q) ? 8'd0 : cnt + 8'd1;
                    if (ce) begin
                        ce_count <= stamp_now;
                        if (slot_adv) begin
                            slot <= slot + 1'b1;
                            left <= left - 1'b1;
                        end else if (drain_left != 0 && !in_stim) begin
                            drain_left <= drain_left - 1'b1;
                        end
                        // count accepted launches only: a not-ready clock re-offers the same
                        // slot, so dut_valid alone would count it twice (model k = accepted)
                        if (dut_valid && dut_o_ready) begin
                            s_n_in <= s_n_in + 1;
                            if (f_full) s_fifo_ovf <= 1'b1;
                            else begin
                                f_phase[f_wr[FD-1:0]] <= dut_phase;
                                f_stamp[f_wr[FD-1:0]] <= stamp_now;
                                f_wr <= f_wr + 1'b1;
                            end
                        end
                        if (dut_o_valid) begin
                            s_n_out <= s_n_out + 1;
                            if (s_out_words[OUT_AW]) s_out_ovf <= 1'b1;
                            else begin
                                out_we  <= 1'b1;
                                out_din <= {stamp_now[19:0], dut_o_sin};
                                s_crc   <= crc32_word(s_crc, {stamp_now[19:0], dut_o_sin});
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

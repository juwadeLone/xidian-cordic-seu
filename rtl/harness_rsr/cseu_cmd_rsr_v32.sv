// RSR v3.2: copy of cseu_cmd_rsr_v31.sv, PING version 5
`timescale 1ns/1ps
// RSR v3.1 command engine (D155; scheme docs/protection_prestudy/RSR_v3.1_外壳与G4方案_v0.md section 4).
// Copy of cseu_cmd_rsr_v3.sv (kept for the v3 build); the only difference is PING version 4 (the host tells
// the v3.1 harness by it).  LATENCY stays 15: the healthy latency, which is also the largest; with an end
// stage removed the v3.1 DUT takes 14 or 13 clocks (F3), the run controller does not depend on it.
// v3 header follows for reference:
// RSR v3 command engine (D115, scheme handed over by the analysis session, author 「确认转交」).
// Derived from cseu_cmd_rsr_v1.sv (kept for the v1 build); differences vs v1:
//   - PING version 3 (the host tells the v3 harness by it);
//   - RSR_STAT: alarm8 = the DUT's o_alarm (held until i_clear), src8 = 0 (v3 has no sentinel);
//     flags bit1 (v1 event-queue overflow) = 0, v3 has no event queue; the layout is kept;
//   - RSR_SENT (0x16) removed: NAK reason 2 (unknown command);
//   - no sentinel / heartbeat inputs.
// v1 header follows for reference:
// Command engine of the RSR injection harness: UART frames <-> stimulus RAM, run controller,
// output RAM, SEM bridge, identity, plus the RSR control/status/event commands of
// docs/protection_prestudy/RSR工程方案_v0.md §6.2.  Derived from rtl/harness/cseu_cmd.sv
// (frozen; not modified); the frame format and all original commands are unchanged.
//
//   request   A5 | cmd | len[15:0] | payload[len] | chk          chk = XOR of cmd, len bytes, payload
//   reply     5A | rcmd | st[15:0] | len[15:0] | payload[len] | chk   chk = XOR of rcmd..payload
//             rcmd = cmd | 0x80, or 0xFF (NAK: payload = cmd, reason)
//
//   01 PING      -                          -> id block (26 B); magic "CSER", version 3 (v3)
//   02 WR_STIM   addr16, word16 * n         -> n16 (words written; written as they arrive)
//   03 RD_STIM   addr16, count16 (<= 32767)  -> word16 * count
//   04 CRC_STIM  addr16, count16            -> crc32, count16      (zlib CRC-32 of the LE bytes)
//   05 RUN       start16, count16, out_base16, m8, drain16 -> run summary (37 B), after the run
//   06 RD_OUT    addr16, count16            -> word32 * count
//   07 SUMMARY   -                          -> run summary of the last run
//   10 SEM_CMD   timeout_ms16, ascii...     -> every byte the SEM printed until it was quiet for
//                                              QUIET_CYC clocks (or the timeout), FIFO drained
//   11 SEM_READ  -                          -> every byte waiting in the SEM FIFO, drained
//   12 STATUS    -                          -> sem fifo level16, quiet32, rx_drop16
//   08 NET_CFG   dst_mac 6 B, dst_ip 4 B    -> (empty)      set UDP destination (wire order)
//   09 UDP_OUT   base16, count16, tag16    -> pkts16, words32, status16   after all sent; pkts/words as actually sent (D016)
//   13 RSR_CFG   u32: en0, clear1, force_load2, dwell[15:8], mask[28:16]
//                                              -> (empty); en/dwell/mask are levels, clear and
//                                                 force_load are one-clock pulses, dropped while
//                                                 a RUN is busy (pipeline must be empty)
//   14 RSR_STAT  -                          -> mask16, pos8, roving8, cmp32, mis32,
//                                              notready32, nevents32, flags8, alarm8, src8  (23 B;
//                                              flags bit0 = harness event FIFO overflow;
//                                              bit1 = 0 in v3, no DUT event queue; D116)
//   15 RSR_EV    base16, count16 (<= 128)   -> 8 B * count: {stamp32, type8, stage8, cand16}
//   (16 RSR_SENT of v1 is not implemented in v3: NAK reason 2)
//   NAK reasons: 1 checksum, 2 unknown command, 3 payload too long, 4 bad length, 5 run busy
//
// st[15:0]: 0 initialization, 1 observation, 2 correction, 3 classification, 4 injection,
// 5 essential, 6 uncorrectable (SEM status pins), 7 SEM idle, 8 heartbeat seen since the last
// reply, 9 run busy, 10 SEM FIFO overflow (sticky), 11 request bytes dropped (sticky),
// 12 SEM_CMD ended by its timeout, 13 DNA valid, 14-15 0.
module cseu_cmd_rsr_v32 #(
    parameter integer STIM_AW   = 16,
    parameter integer OUT_AW    = 16,
    parameter integer SEM_TX_AW = 11,
    parameter integer CLK_HZ    = 100_000_000,
    parameter integer QUIET_CYC = 200_000,       // 2 ms without a SEM byte = reply complete
    parameter integer BAUD_DIV  = 868,
    parameter [7:0]   ITER      = 8'd13,
    parameter [7:0]   OUT_W     = 8'd12,
    parameter [7:0]   LATENCY   = 8'd15
) (
    input  wire               clk,
    input  wire               rst,
    // UART
    input  wire               rx_v,
    input  wire [7:0]         rx_b,
    output reg                tx_send,
    output reg  [7:0]         tx_byte,
    input  wire               tx_busy,
    input  wire               tx_done,
    // stimulus RAM
    output reg                stim_we,
    output reg  [STIM_AW-1:0] stim_waddr,
    output reg  [15:0]        stim_din,
    output reg  [STIM_AW-1:0] stim_raddr,
    input  wire [15:0]        stim_dout,
    // output RAM read
    output reg  [OUT_AW-1:0]  out_raddr,
    input  wire [31:0]        out_dout,
    // run controller
    output reg                run_start,
    output reg  [15:0]        run_start_addr, run_count, run_out_base, run_drain,
    output reg  [7:0]         run_m,
    input  wire               run_busy,
    input  wire               run_done,
    input  wire [31:0]        s_n_in, s_n_out, s_mismatch, s_lat_err, s_underflow,
    input  wire [31:0]        s_ce_count, s_clk_count, s_crc,
    input  wire               s_fifo_ovf, s_out_ovf,
    input  wire [OUT_AW:0]    s_out_words,
    // SEM bridge
    output reg                sem_push,
    output reg  [7:0]         sem_byte,
    input  wire               sem_full,
    output reg                sem_pop,
    input  wire [7:0]         sem_rep_byte,
    input  wire [SEM_TX_AW:0] sem_level,
    input  wire [31:0]        sem_quiet,
    input  wire               sem_tx_ovf,
    // SEM status pins
    input  wire [6:0]         sem_status,      // init, obs, corr, class, inj, ess, uncorr
    input  wire               sem_heartbeat,
    // identity
    input  wire [31:0]        usr_access,
    input  wire [56:0]        dna,
    input  wire               dna_valid,
    // UDP read-back (task 20261109-lab-udp1): quasi-static parameter bus plus a
    // toggle handshake; udp_start_t/udp_done_t are synchronised on both sides
    output reg                udp_start_t,
    output reg  [15:0]        udp_base, udp_count, udp_tag,
    output wire [47:0]        net_mac,
    output wire [31:0]        net_ip,
    input  wire               udp_done_t,
    input  wire [15:0]        udp_status,
    input  wire [15:0]        udp_sent_w,
    input  wire [15:0]        udp_sent_p,
    // RSR DUT configuration (levels) and one-clock pulses; see design note §4
    output reg                rsr_en,
    output reg  [7:0]         rsr_dwell,
    output reg  [12:0]        rsr_force_mask,
    output reg                rsr_clear,
    output reg                rsr_force_load,
    // RSR observability (cseu_harness_rsr): status, cumulative counters, event FIFO read port
    input  wire [12:0]        rsr_mask,
    input  wire [3:0]         rsr_pos,
    input  wire               rsr_roving,
    input  wire [31:0]        rsr_cmp, rsr_mis, rsr_notready, rsr_ev_count,
    input  wire               rsr_ev_ovf,
    output reg  [6:0]         ev_raddr,
    input  wire [63:0]        ev_dout,           // {stamp32, type8, stage8, cand16} of entry ev_raddr
    // RSR v3: the DUT's alarm (held until i_clear)
    input  wire               rsr_alarm
);
    localparam integer ARGS = 34;
    localparam [7:0] C_PING = 8'h01, C_WR_STIM = 8'h02, C_RD_STIM = 8'h03, C_CRC_STIM = 8'h04,
                     C_RUN = 8'h05, C_RD_OUT = 8'h06, C_SUMMARY = 8'h07, C_SEM_CMD = 8'h10,
                     C_SEM_READ = 8'h11, C_STATUS = 8'h12, C_NET_CFG = 8'h08, C_UDP_OUT = 8'h09,
                     C_RSR_CFG = 8'h13, C_RSR_STAT = 8'h14, C_RSR_EV = 8'h15;
    localparam [2:0] SRC_REG = 3'd0, SRC_STIM = 3'd1, SRC_OUT = 3'd2, SRC_SEM = 3'd3, SRC_EVT = 3'd4;

    // ---------------- request parser ----------------
    localparam [2:0] P_SYNC = 3'd0, P_CMD = 3'd1, P_L0 = 3'd2, P_L1 = 3'd3, P_PAY = 3'd4, P_CHK = 3'd5,
                     P_BUSY = 3'd6;
    reg [2:0]  ps;
    reg [7:0]  cmd, chk;
    reg [15:0] len, idx;
    reg [7:0]  args [0:ARGS-1];
    reg [7:0]  wlo;
    reg [15:0] wcount;
    reg        chk_ok;
    reg        exec_go;
    reg [15:0] rx_drop;
    reg        reply_done;            // pulse from the reply serializer: the parser may accept a new request

    always @(posedge clk) begin
        exec_go <= 1'b0;
        stim_we <= 1'b0;
        if (rst) begin
            ps <= P_SYNC; rx_drop <= 0;
        end else if (rx_v) begin
            case (ps)
                P_SYNC: if (rx_b == 8'hA5) ps <= P_CMD;
                P_CMD:  begin cmd <= rx_b; chk <= rx_b; ps <= P_L0; end
                P_L0:   begin len[7:0] <= rx_b; chk <= chk ^ rx_b; ps <= P_L1; end
                P_L1:   begin
                    len[15:8] <= rx_b; chk <= chk ^ rx_b; idx <= 0; wcount <= 0;
                    ps <= ({rx_b, len[7:0]} == 16'd0) ? P_CHK : P_PAY;
                end
                P_PAY:  begin
                    chk <= chk ^ rx_b;
                    if (idx < ARGS) args[idx] <= rx_b;
                    if (cmd == C_WR_STIM) begin
                        if (idx == 0)      stim_waddr[7:0] <= rx_b;
                        else if (idx == 1) stim_waddr[STIM_AW-1:8] <= rx_b[STIM_AW-9:0];
                        else if (!idx[0])  wlo <= rx_b;
                        else begin
                            stim_we  <= 1'b1;
                            stim_din <= {rx_b, wlo};
                        end
                    end
                    idx <= idx + 1'b1;
                    if (idx + 1'b1 == len) ps <= P_CHK;
                end
                P_CHK:  begin chk_ok <= (rx_b == chk); exec_go <= 1'b1; ps <= P_BUSY; end
                default: rx_drop <= rx_drop + 1'b1;      // P_BUSY: host must wait for the reply
            endcase
        end else if (ps == P_BUSY && reply_done) begin
            ps <= P_SYNC;
        end
        // a written word advances the address and the count one clock later
        if (stim_we) begin stim_waddr <= stim_waddr + 1'b1; wcount <= wcount + 1'b1; end
    end

    // ---------------- executor + reply ----------------
    localparam [3:0] E_IDLE = 4'd0, E_CRC_A = 4'd1, E_CRC_W = 4'd2, E_CRC_D = 4'd3, E_RUN = 4'd4,
                     E_SEMPUSH = 4'd5, E_SEMWAIT = 4'd6, E_TX_HDR = 4'd7, E_TX_ADDR = 4'd8,
                     E_TX_WAIT = 4'd9, E_TX_GET = 4'd10, E_TX_SEND = 4'd11, E_TX_DONE = 4'd12,
                     E_UDP_WAIT = 4'd13, E_UDP_RES = 4'd14;
    reg [3:0]  es;
    reg [7:0]  rr [0:47];             // reply payload for SRC_REG
    reg [7:0]  rcmd;
    reg [15:0] rlen;
    reg [2:0]  rsrc;
    reg [15:0] rbase;
    reg [15:0] st;
    reg [15:0] k;                     // payload byte index
    reg [2:0]  h;                     // header byte index
    reg [7:0]  rchk;
    reg [1:0]  phase;                 // 0 header, 1 payload, 2 checksum
    reg        hb_seen, sem_timeout;
    reg [31:0] crc;
    reg [15:0] crc_n, crc_left;
    reg [15:0] sem_i;
    reg [31:0] t_cnt, to_cyc;

    // UDP read-back state (task 20261109-lab-udp1): NET_CFG registers and the
    // udp_done_t toggle synchroniser (eth_clk -> clk)
    reg [47:0] net_mac_r;
    reg [31:0] net_ip_r;
    assign net_mac = net_mac_r;
    assign net_ip  = net_ip_r;
    (* ASYNC_REG = "TRUE" *) reg [1:0] done_s = 2'b00;
    // Result bus (status, words sent, datagrams sent): written by cseu_udp_tx in the clock
    // of the done toggle and held until the next transfer.  It is registered here every
    // clock but read only in E_UDP_RES, RES_WAIT clocks after the synchronised done edge,
    // when every bit has long settled (D016; a multi-bit bus must not be read on the edge).
    localparam [3:0] RES_WAIT = 4'd4;
    reg [47:0] res_s0, res_s1;
    reg        done_d, done_pulse;
    always @(posedge clk) begin
        if (rst) begin
            done_s <= 2'b00; res_s0 <= 48'd0; res_s1 <= 48'd0;
            done_d <= 1'b0; done_pulse <= 1'b0;
        end else begin
            done_s[0] <= udp_done_t;  done_s[1] <= done_s[0];
            res_s0    <= {udp_sent_p, udp_sent_w, udp_status};  res_s1 <= res_s0;
            done_d     <= done_s[1];
            done_pulse <= done_s[1] ^ done_d;
        end
    end

    wire [15:0] a01 = {args[1], args[0]};
    wire [15:0] a23 = {args[3], args[2]};
    wire [15:0] a45 = {args[5], args[4]};
    wire [15:0] a78 = {args[8], args[7]};

    function [31:0] crc32_byte(input [31:0] c0, input [7:0] d);
        integer i;
        reg [31:0] c;
        begin
            c = c0;
            for (i = 0; i < 8; i = i + 1)
                c = (c[0] ^ d[i]) ? ((c >> 1) ^ 32'hEDB88320) : (c >> 1);
            crc32_byte = c;
        end
    endfunction

    task automatic put32(input integer o, input [31:0] v);
        begin rr[o] <= v[7:0]; rr[o+1] <= v[15:8]; rr[o+2] <= v[23:16]; rr[o+3] <= v[31:24]; end
    endtask

    task automatic put_summary;
        begin
            put32(0, s_n_in); put32(4, s_n_out); put32(8, s_mismatch); put32(12, s_lat_err);
            put32(16, s_underflow); put32(20, s_ce_count); put32(24, s_clk_count); put32(28, s_crc);
            put32(32, {{(31-OUT_AW){1'b0}}, s_out_words});
            rr[36] <= {6'd0, s_out_ovf, s_fifo_ovf};
        end
    endtask

    wire sem_idle = ~(sem_status[0] | sem_status[1] | sem_status[2] | sem_status[3] | sem_status[4]);
    wire [15:0] st_now = {2'b00, dna_valid, sem_timeout, (rx_drop != 0), sem_tx_ovf, run_busy, hb_seen,
                          sem_idle, sem_status};

    // reply byte for the current position
    reg [7:0] cur;
    always @(*) begin
        case (h)
            3'd0: cur = 8'h5A;      3'd1: cur = rcmd;
            3'd2: cur = st[7:0];    3'd3: cur = st[15:8];
            3'd4: cur = rlen[7:0];  default: cur = rlen[15:8];
        endcase
    end

    integer j;
    always @(posedge clk) begin
        run_start <= 1'b0; sem_push <= 1'b0; sem_pop <= 1'b0; tx_send <= 1'b0; reply_done <= 1'b0;
        // clear / force_load reach the DUT ungated by ce and take effect on any clock; they are
        // only meaningful with the pipeline empty, i.e. while no RUN is busy (a finished RUN has
        // drained the pipeline).  A pulse arriving during a run is swallowed, not delayed.
        rsr_clear <= 1'b0; rsr_force_load <= 1'b0;
        // udp_start_t is a toggle, not a pulse: it keeps its level between commands
        if (sem_heartbeat) hb_seen <= 1'b1;
        if (rst) begin
            es <= E_IDLE; hb_seen <= 1'b0; sem_timeout <= 1'b0;
            net_mac_r <= 48'd0; net_ip_r <= 32'd0; udp_start_t <= 1'b0;
            rsr_en <= 1'b0; rsr_dwell <= 8'd3; rsr_force_mask <= 13'd0;
        end else case (es)
            E_IDLE: if (exec_go) begin
                rsrc <= SRC_REG; rbase <= 0; rlen <= 0; rcmd <= cmd | 8'h80; sem_timeout <= 1'b0;
                if (!chk_ok) begin
                    rcmd <= 8'hFF; rr[0] <= cmd; rr[1] <= 8'd1; rlen <= 2; es <= E_TX_HDR;
                end else if (len > ARGS && cmd != C_WR_STIM) begin
                    rcmd <= 8'hFF; rr[0] <= cmd; rr[1] <= 8'd3; rlen <= 2; es <= E_TX_HDR;
                end else case (cmd)
                    C_PING: begin
                        rr[0] <= "C"; rr[1] <= "S"; rr[2] <= "E"; rr[3] <= "R"; rr[4] <= 8'd5;
                        rr[5] <= ITER; rr[6] <= OUT_W; rr[7] <= LATENCY;
                        put32(8, usr_access);
                        put32(12, dna[31:0]); put32(16, {7'd0, dna[56:32]});
                        rr[20] <= {7'd0, dna_valid}; rr[21] <= STIM_AW; rr[22] <= OUT_AW;
                        rr[23] <= BAUD_DIV[7:0]; rr[24] <= BAUD_DIV[15:8]; rr[25] <= CLK_HZ / 1_000_000;
                        rlen <= 26; es <= E_TX_HDR;
                    end
                    C_WR_STIM: begin
                        if (len < 2 || len[0]) begin
                            rcmd <= 8'hFF; rr[0] <= cmd; rr[1] <= 8'd4; rlen <= 2;
                        end else begin
                            rr[0] <= wcount[7:0]; rr[1] <= wcount[15:8]; rlen <= 2;
                        end
                        es <= E_TX_HDR;
                    end
                    C_RD_STIM: begin
                        if (len != 4 || a23[15]) begin rcmd <= 8'hFF; rr[0] <= cmd; rr[1] <= 8'd4; rlen <= 2; end
                        else begin rsrc <= SRC_STIM; rbase <= a01; rlen <= {a23[14:0], 1'b0}; end
                        es <= E_TX_HDR;
                    end
                    C_CRC_STIM: begin
                        if (len != 4) begin rcmd <= 8'hFF; rr[0] <= cmd; rr[1] <= 8'd4; rlen <= 2; es <= E_TX_HDR; end
                        else begin
                            crc <= 32'hFFFFFFFF; stim_raddr <= a01[STIM_AW-1:0]; crc_left <= a23; crc_n <= a23;
                            es <= (a23 == 0) ? E_CRC_D : E_CRC_A;
                        end
                    end
                    C_RUN: begin
                        if (len != 9) begin rcmd <= 8'hFF; rr[0] <= cmd; rr[1] <= 8'd4; rlen <= 2; es <= E_TX_HDR; end
                        else if (run_busy) begin rcmd <= 8'hFF; rr[0] <= cmd; rr[1] <= 8'd5; rlen <= 2; es <= E_TX_HDR; end
                        else begin
                            run_start_addr <= a01; run_count <= a23; run_out_base <= a45; run_m <= args[6];
                            run_drain <= a78; run_start <= 1'b1; es <= E_RUN;
                        end
                    end
                    C_RD_OUT: begin
                        if (len != 4 || a23 > 16'd16383) begin rcmd <= 8'hFF; rr[0] <= cmd; rr[1] <= 8'd4; rlen <= 2; end
                        else begin rsrc <= SRC_OUT; rbase <= a01; rlen <= {a23[13:0], 2'b00}; end
                        es <= E_TX_HDR;
                    end
                    C_SUMMARY: begin put_summary; rlen <= 37; es <= E_TX_HDR; end
                    C_SEM_CMD: begin
                        if (len < 2) begin rcmd <= 8'hFF; rr[0] <= cmd; rr[1] <= 8'd4; rlen <= 2; es <= E_TX_HDR; end
                        else begin
                            sem_i <= 16'd2;
                            to_cyc <= a01 * (CLK_HZ / 1000);
                            es <= E_SEMPUSH;
                        end
                    end
                    C_SEM_READ: begin rsrc <= SRC_SEM; rlen <= sem_level; es <= E_TX_HDR; end
                    C_STATUS: begin
                        rr[0] <= sem_level[7:0]; rr[1] <= {{(15-SEM_TX_AW){1'b0}}, sem_level[SEM_TX_AW:8]};
                        put32(2, sem_quiet); rr[6] <= rx_drop[7:0]; rr[7] <= rx_drop[15:8];
                        rlen <= 8; es <= E_TX_HDR;
                    end
                    C_NET_CFG: begin
                        if (len != 10) begin rcmd <= 8'hFF; rr[0] <= cmd; rr[1] <= 8'd4; rlen <= 2; end
                        else begin
                            // payload bytes are in wire order: first byte is the MSB
                            net_mac_r <= {args[0], args[1], args[2], args[3], args[4], args[5]};
                            net_ip_r  <= {args[6], args[7], args[8], args[9]};
                            rlen <= 0;
                        end
                        es <= E_TX_HDR;
                    end
                    C_UDP_OUT: begin
                        if (len != 6 || a23 == 16'd0 ||
                            ({1'b0, a01} + {1'b0, a23}) > 17'h10000) begin
                            rcmd <= 8'hFF; rr[0] <= cmd; rr[1] <= 8'd4; rlen <= 2; es <= E_TX_HDR;
                        end else if (run_busy) begin
                            // the output buffer is still being written: refuse rather than
                            // stream a torn readback (same reason code as RUN busy)
                            rcmd <= 8'hFF; rr[0] <= cmd; rr[1] <= 8'd5; rlen <= 2; es <= E_TX_HDR;
                        end else begin
                            udp_base <= a01; udp_count <= a23; udp_tag <= a45;
                            udp_start_t <= ~udp_start_t;
                            t_cnt <= 32'd0; to_cyc <= CLK_HZ / 10;   // 100 ms >> worst ~10 ms
                            es <= E_UDP_WAIT;
                        end
                    end
                    C_RSR_CFG: begin
                        // u32 payload: bit0 en, bit1 clear(pulse), bit2 force_load(pulse),
                        // bits[15:8] dwell, bits[28:16] force_mask; other bits ignored
                        if (len != 4) begin rcmd <= 8'hFF; rr[0] <= cmd; rr[1] <= 8'd4; rlen <= 2; es <= E_TX_HDR; end
                        else begin
                            rsr_en          <= args[0][0];
                            rsr_dwell       <= args[1];
                            rsr_force_mask  <= {args[3][4:0], args[2]};
                            rsr_clear       <= args[0][1] & ~run_busy;
                            rsr_force_load  <= args[0][2] & ~run_busy;
                            rlen <= 0;
                        end
                        es <= E_TX_HDR;
                    end
                    C_RSR_STAT: begin
                        rr[0] <= rsr_mask[7:0]; rr[1] <= {3'd0, rsr_mask[12:8]};
                        rr[2] <= rsr_pos;      rr[3] <= {7'd0, rsr_roving};
                        put32(4, rsr_cmp); put32(8, rsr_mis); put32(12, rsr_notready);
                        put32(16, rsr_ev_count);
                        rr[20] <= {7'd0, rsr_ev_ovf};          // bit0 FIFO ovf; bit1 (v1 event queue) 0
                        rr[21] <= 8'd0;                        // src: no sentinel in v3
                        rr[22] <= {7'd0, rsr_alarm};
                        rlen <= 23; es <= E_TX_HDR;
                    end
                    C_RSR_EV: begin
                        if (len != 4 || a23 > 16'd128) begin
                            rcmd <= 8'hFF; rr[0] <= cmd; rr[1] <= 8'd4; rlen <= 2; es <= E_TX_HDR;
                        end else begin
                            rsrc <= SRC_EVT; rbase <= a01; rlen <= {a23[7:0], 3'b000};
                        end
                        es <= E_TX_HDR;
                    end
                    default: begin rcmd <= 8'hFF; rr[0] <= cmd; rr[1] <= 8'd2; rlen <= 2; es <= E_TX_HDR; end
                endcase
            end
            // CRC over stimulus words: address -> wait one clock -> two bytes into the CRC
            E_CRC_A: es <= E_CRC_W;
            E_CRC_W: begin
                crc <= crc32_byte(crc32_byte(crc, stim_dout[7:0]), stim_dout[15:8]);
                crc_left <= crc_left - 1'b1;
                stim_raddr <= stim_raddr + 1'b1;
                es <= (crc_left == 16'd1) ? E_CRC_D : E_CRC_A;
            end
            E_CRC_D: begin
                put32(0, ~crc); rr[4] <= crc_n[7:0]; rr[5] <= crc_n[15:8]; rlen <= 6; es <= E_TX_HDR;
            end
            E_RUN: if (run_done) begin put_summary; rlen <= 37; es <= E_TX_HDR; end
            E_UDP_WAIT: begin
                t_cnt <= t_cnt + 32'd1;
                if (done_pulse) begin
                    t_cnt <= 32'd0; es <= E_UDP_RES;
                end else if (t_cnt >= to_cyc) begin
                    rr[0] <= 8'd0; rr[1] <= 8'd0; put32(2, 32'd0);
                    rr[6] <= 8'd0; rr[7] <= 8'h80;              // status | 0x8000 = timed out
                    rlen <= 8; es <= E_TX_HDR;
                end
            end
            E_UDP_RES: begin
                // reply with what was actually sent (D016), read after the bus has settled
                t_cnt <= t_cnt + 32'd1;
                if (t_cnt >= RES_WAIT) begin
                    rr[0] <= res_s1[39:32]; rr[1] <= res_s1[47:40];   // pkts
                    put32(2, {16'd0, res_s1[31:16]});                 // words
                    rr[6] <= res_s1[7:0];   rr[7] <= res_s1[15:8];    // status
                    rlen <= 8; es <= E_TX_HDR;
                end
            end
            E_SEMPUSH: begin
                if (sem_i == len) begin
                    t_cnt <= 0; es <= E_SEMWAIT;
                end else if (!sem_full) begin
                    sem_push <= 1'b1; sem_byte <= args[sem_i]; sem_i <= sem_i + 1'b1;
                end
            end
            E_SEMWAIT: begin
                t_cnt <= t_cnt + 1;
                if (t_cnt >= QUIET_CYC && sem_quiet >= QUIET_CYC) begin
                    rsrc <= SRC_SEM; rlen <= sem_level; es <= E_TX_HDR;
                end else if (t_cnt >= to_cyc && to_cyc != 0) begin
                    sem_timeout <= 1'b1; rsrc <= SRC_SEM; rlen <= sem_level; es <= E_TX_HDR;
                end
            end
            // ---- reply serializer ----
            E_TX_HDR: begin
                st <= st_now; h <= 0; k <= 0; rchk <= 8'd0; phase <= 2'd0; hb_seen <= 1'b0;
                es <= E_TX_GET;
            end
            E_TX_ADDR: begin                          // payload byte k from a RAM: set the address
                if (rsrc == SRC_STIM) stim_raddr <= rbase[STIM_AW-1:0] + k[15:1];
                if (rsrc == SRC_OUT)  out_raddr  <= rbase[OUT_AW-1:0] + k[15:2];
                if (rsrc == SRC_EVT)  ev_raddr   <= rbase[6:0] + k[9:3];
                es <= E_TX_WAIT;
            end
            E_TX_WAIT: es <= E_TX_GET;
            E_TX_GET: begin
                if (phase == 2'd0)      tx_byte <= cur;
                else if (phase == 2'd2) tx_byte <= rchk;
                else case (rsrc)
                    SRC_REG:  tx_byte <= rr[k[5:0]];
                    SRC_STIM: tx_byte <= k[0] ? stim_dout[15:8] : stim_dout[7:0];
                    SRC_OUT:  tx_byte <= out_dout[8*k[1:0] +: 8];
                    SRC_EVT:  tx_byte <= ev_dout[8*k[2:0] +: 8];
                    default:  tx_byte <= sem_rep_byte;
                endcase
                es <= E_TX_SEND;
            end
            E_TX_SEND: if (!tx_busy) begin
                tx_send <= 1'b1;
                if (phase != 2'd0 || h != 0) rchk <= rchk ^ tx_byte;
                if (phase == 2'd1 && rsrc == SRC_SEM) sem_pop <= 1'b1;
                es <= E_TX_DONE;
            end
            E_TX_DONE: if (tx_done) begin
                if (phase == 2'd0) begin
                    if (h == 3'd5) begin
                        phase <= (rlen == 0) ? 2'd2 : 2'd1;
                        es <= (rlen != 0 && (rsrc == SRC_STIM || rsrc == SRC_OUT || rsrc == SRC_EVT)) ? E_TX_ADDR : E_TX_GET;
                    end else begin
                        h <= h + 1'b1; es <= E_TX_GET;
                    end
                end else if (phase == 2'd1) begin
                    if (k + 1'b1 == rlen) begin
                        phase <= 2'd2; es <= E_TX_GET;
                    end else begin
                        k <= k + 1'b1;
                        es <= (rsrc == SRC_STIM || rsrc == SRC_OUT || rsrc == SRC_EVT) ? E_TX_ADDR : E_TX_GET;
                    end
                end else begin
                    reply_done <= 1'b1; es <= E_IDLE;
                end
            end
            default: es <= E_IDLE;
        endcase
    end
endmodule

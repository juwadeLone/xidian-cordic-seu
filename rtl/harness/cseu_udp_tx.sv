`timescale 1ns/1ps
// UDP read-back transmitter (task 20261109-lab-udp1 §1).  Runs in the 125 MHz Ethernet
// clock domain (eth_clk from cseu_eth_clk).  One UDP_OUT request becomes ONE
// udp_tx_engine transaction whose payload stream is a concatenation of per-datagram
// records:
//
//   [16-byte header][nwords*4 data bytes]   repeated; every full datagram carries
//   exactly 256 words, so its stream footprint is 16+1024 = 1040 bytes = the engine's
//   MAX_PLD.  The engine therefore chunks the stream exactly on datagram boundaries:
//   chunk k becomes datagram k, and the last (short) chunk becomes the last datagram.
//
//   header (little-endian, task card §1.4):
//     "CSEU" | tag u16 | seq u16 | base u32 (word address) | nwords u16 | flags u16
//     flags bit0 = last datagram of this UDP_OUT; data follows, same byte order as RD_OUT.
//
// Command-domain handshake (task card §1.2): udp_start_t / udp_done_t are toggle
// signals through 2-flop synchronisers; base/count/tag/dst MAC/dst IP are
// quasi-static -- latched once at the start edge and held for the whole transfer.
// The result bus back to the command domain (udp_status, udp_sent_w, udp_sent_p) is
// written in the same clock as the udp_done_t toggle and then held until the next
// transfer; cseu_cmd samples it a few clocks after the synchronised done edge.
// All sysclk <-> eth_clk paths are bounded by set_max_delay -datapath_only in
// vivado/cseu_impl.tcl (D016).
//
// The output buffer is read through port B of the dual-port BRAM in cseu_harness
// (registered read, one clock of latency -- S_DATF/S_DATW cover it).
module cseu_udp_tx #(
    parameter integer OUT_AW        = 16,
    parameter [47:0]  BOARD_MAC_ADDR = 48'h00_11_22_33_44_55,
    parameter [31:0]  BOARD_IP_ADDR  = 32'hC0A8_0104,   // 192.168.1.4 (task card §1.3)
    parameter integer WORDS_PER_PKT  = 256,             // 256*4+16 = 1040 = MAX_PLD
    parameter integer MAX_PLD        = 1040
) (
    input  wire               eth_clk,
    input  wire               rst,              // 100 MHz domain level (POR)
    input  wire               mmcm_locked,
    // command domain -> here (quasi-static; see header comment)
    input  wire               udp_start_t,
    input  wire [15:0]        udp_base,
    input  wire [15:0]        udp_count,
    input  wire [15:0]        udp_tag,
    input  wire [47:0]        net_mac,
    input  wire [31:0]        net_ip,
    // output buffer read port (port B, cseu_harness)
    output reg  [OUT_AW-1:0]  out_raddr,
    input  wire [31:0]        out_rdata,
    // GMII byte stream (before gmii_to_rgmii in cseu_top)
    output wire               gmii_tx_dv,
    output wire               gmii_tx_err,
    output wire [7:0]         gmii_td,
    // here -> command domain
    output reg                udp_done_t,
    output reg  [15:0]        udp_status,
    output reg  [15:0]        udp_sent_w,       // data words actually streamed (D016)
    output reg  [15:0]        udp_sent_p        // datagrams actually streamed (D016)
);
    localparam [3:0] S_IDLE = 4'd0, S_PKT = 4'd1, S_HDR = 4'd2, S_DATF = 4'd3,
                         S_DATW = 4'd4, S_DAT = 4'd5, S_TAIL = 4'd6;
    localparam [15:0] WPP = WORDS_PER_PKT;

    // ---------------- resets and toggle synchronisers ----------------
    (* ASYNC_REG = "TRUE" *) reg [1:0] rst_s    = 2'b11;
    (* ASYNC_REG = "TRUE" *) reg [1:0] start_s  = 2'b00;
    (* ASYNC_REG = "TRUE" *) reg [1:0] lock_s   = 2'b00;
    reg        rst_e, start_d, start_pulse;
    wire       eng_busy, eng_done, pld_tvalid, pld_tready, fil_vld;
    wire [128:0] eng_status;
    wire [7:0]  fil_data;
    wire       eth_vld;
    wire [7:0]  eth_data;
    reg  [3:0]  state;

    always @(posedge eth_clk) begin
        rst_s   <= {rst_s[0],   rst};
        start_s <= {start_s[0], udp_start_t};
        lock_s  <= {lock_s[0],  mmcm_locked};
        rst_e   <= rst_s[1] | ~lock_s[1];
    end
    always @(posedge eth_clk) begin
        if (rst_e) begin start_d <= 1'b0; start_pulse <= 1'b0; end
        else begin
            start_d     <= start_s[1];
            start_pulse <= start_s[1] ^ start_d;
        end
    end

    // ---------------- latched transfer parameters ----------------
    reg [15:0] base_r, count_r, tag_r;
    reg [47:0] mac_r;
    reg [31:0] ip_r;
    reg [31:0] eng_len;          // total payload bytes = npkts*16 + count*4
    reg [15:0] sent_w;           // data words already streamed
    reg [15:0] pkt_seq, pkt_nw;
    reg [OUT_AW-1:0] pkt_base;   // absolute word address of this packet's first word
    reg        pkt_last, cfg_ok, busy_err;
    reg        eng_start;
    reg [3:0]  h_i;              // header byte index 0..15
    reg [15:0] d_i;              // data byte index within the packet 0..4*nw-1

    wire [15:0] remain_w = count_r - sent_w;
    wire        last_nxt = (remain_w <= WPP);
    wire [15:0] nw_nxt   = last_nxt ? remain_w : WPP;
    wire [31:0] pkt_base32 = pkt_base;   // zero-extended word address

    function [7:0] hdr_byte(input [3:0] i);
        case (i)
            4'd0:  hdr_byte = 8'h43;                    // 'C'
            4'd1:  hdr_byte = 8'h53;                    // 'S'
            4'd2:  hdr_byte = 8'h45;                    // 'E'
            4'd3:  hdr_byte = 8'h55;                    // 'U'
            4'd4:  hdr_byte = tag_r[7:0];
            4'd5:  hdr_byte = tag_r[15:8];
            4'd6:  hdr_byte = pkt_seq[7:0];
            4'd7:  hdr_byte = pkt_seq[15:8];
            4'd8:  hdr_byte = pkt_base32[7:0];
            4'd9:  hdr_byte = pkt_base32[15:8];
            4'd10: hdr_byte = pkt_base32[23:16];
            4'd11: hdr_byte = pkt_base32[31:24];
            4'd12: hdr_byte = pkt_nw[7:0];
            4'd13: hdr_byte = pkt_nw[15:8];
            4'd14: hdr_byte = pkt_last ? 8'h01 : 8'h00;
            default: hdr_byte = 8'h00;                   // flags[15:8]
        endcase
    endfunction

    wire [7:0] pld_tdata = (state == S_HDR)  ? hdr_byte(h_i)
                         : (state == S_DAT) ? out_rdata[8*d_i[1:0] +: 8]
                         : 8'h00;
    // tvalid must be a function of the CURRENT state, not a registered flag: a
    // registered flag stays high for one extra clock after S_HDR/S_DAT -> S_DATW/
    // S_PKT/S_TAIL transitions and the engine would latch a spurious 0x00 byte.
    assign pld_tvalid = (state == S_HDR) || (state == S_DAT);

    // ---------------- engine + eth_tx ----------------
    udp_tx_engine #(.MAX_PLD(MAX_PLD)) u_engine (
        .clk(eth_clk), .rst(rst_e), .start(eng_start),
        .length(eng_len), .pc_mac(mac_r), .pc_ip(ip_r),
        .busy(eng_busy), .done(eng_done),
        .pld_tdata(pld_tdata), .pld_tvalid(pld_tvalid), .pld_tready(pld_tready),
        .status(eng_status), .fil_data_vld(fil_vld), .fil_data(fil_data));

    udp_eth_tx #(.BOARD_MAC_ADDR(BOARD_MAC_ADDR), .BOARD_IP_ADDR(BOARD_IP_ADDR)) u_eth_tx (
        .clk(eth_clk), .rst(rst_e), .status(eng_status),
        .fil_data_vld(fil_vld), .fil_data(fil_data),
        .po_data_vld(eth_vld), .po_data(eth_data));

    assign gmii_tx_dv  = eth_vld;
    assign gmii_tx_err = 1'b0;
    assign gmii_td     = eth_data;

    // ---------------- FSM ----------------
    always @(posedge eth_clk) begin
        eng_start <= 1'b0;
        if (rst_e) begin
            state      <= S_IDLE;
            sent_w     <= 16'd0;
            pkt_seq    <= 16'd0;
            udp_done_t <= 1'b0;
            udp_status <= 16'd0;
            udp_sent_w <= 16'd0;
            udp_sent_p <= 16'd0;
            eng_len    <= 32'd0;
            pkt_base   <= {OUT_AW{1'b0}};
            pkt_nw     <= 16'd0;
            pkt_last   <= 1'b0;
            cfg_ok     <= 1'b0;
            busy_err   <= 1'b0;
            h_i        <= 4'd0;
            d_i        <= 16'd0;
            out_raddr  <= {OUT_AW{1'b0}};
        end else begin
            if (start_pulse) begin
                if (state == S_IDLE) begin
                    // latch the quasi-static command-domain parameters
                    base_r   <= udp_base;
                    count_r  <= udp_count;
                    tag_r    <= udp_tag;
                    mac_r    <= net_mac;
                    ip_r     <= net_ip;
                    sent_w   <= 16'd0;
                    pkt_seq  <= 16'd0;
                    cfg_ok   <= (net_mac != 48'd0) && (net_ip != 32'd0);   // both set (D016)
                    busy_err <= 1'b0;
                    eng_len  <= ({16'd0, udp_count} * 32'd4) +
                                ((({1'b0, udp_count} + 17'd255) >> 8) * 32'd16);
                    state    <= S_PKT;
                end else begin
                    busy_err <= 1'b1;    // unreachable via the serial command path
                end
            end
            case (state)
                S_IDLE: ;
                S_PKT: begin
                    // configure the packet starting at sent_w; arm the engine on packet 0
                    pkt_base <= base_r + sent_w;
                    pkt_nw   <= nw_nxt;
                    pkt_last <= last_nxt;
                    h_i      <= 4'd0;
                    d_i      <= 16'd0;
                    if (sent_w == 16'd0 && pkt_seq == 16'd0) eng_start <= 1'b1;
                    state    <= S_HDR;
                end
                S_HDR: begin
                    if (pld_tvalid && pld_tready) begin
                        if (h_i == 4'd15) begin h_i <= 4'd0; state <= S_DATF; end
                        else h_i <= h_i + 4'd1;
                    end
                end
                S_DATF: begin
                    out_raddr <= pkt_base + (d_i >> 2);
                    state     <= S_DATW;
                end
                S_DATW: state <= S_DAT;
                S_DAT: begin
                    if (pld_tvalid && pld_tready) begin
                        if (d_i == (pkt_nw << 2) - 16'd1) begin
                            // packet complete
                            sent_w <= sent_w + pkt_nw;
                            d_i     <= 16'd0;
                            if (pkt_last) state <= S_TAIL;
                            else begin
                                pkt_seq <= pkt_seq + 16'd1;
                                state   <= S_PKT;
                            end
                        end else begin
                            d_i <= d_i + 16'd1;
                            if (d_i[1:0] == 2'd3) begin
                                // finished a word: prefetch the next one's address
                                out_raddr <= pkt_base + ((d_i >> 2) + 16'd1);
                                state     <= S_DATW;
                            end
                        end
                    end
                end
                S_TAIL: begin
                    if (eng_done) begin
                        udp_done_t <= ~udp_done_t;
                        udp_status <= {14'd0, busy_err, cfg_ok};
                        udp_sent_w <= sent_w;
                        udp_sent_p <= pkt_seq + 16'd1;
                        state      <= S_IDLE;
                    end
                end
                default: state <= S_IDLE;
            endcase
        end
    end
endmodule

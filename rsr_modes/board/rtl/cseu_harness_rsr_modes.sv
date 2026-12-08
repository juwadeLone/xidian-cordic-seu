// modes_board multi-mode RSR harness: derived from cseu_harness_rsr_v32 (kept below for
// reference).  Differences vs v32: DUT interface carries {x,y,z}/{q0,q1}, run controller is
// cseu_run_modes with USE_READY=1; the RSR observability block (ce counter, cmp/mis
// popcounts, event FIFO) and cseu_cmd_rsr_v32 are unchanged -- the top feeds them from
// the harness-side event observer, exactly as cseu_rsr_top_v4p_v4 does.
// RSR v3.2: copy of cseu_harness_rsr_v31.sv, command engine cseu_cmd_rsr_v32, PING latency 16
`timescale 1ns/1ps
// Injection harness of the RSR v3.1 build (D155; scheme docs/protection_prestudy/RSR_v3.1_外壳与G4方案_v0.md
// handed over by the analysis session, author 「确认转交」).  Copy of cseu_harness_rsr_v3.sv (kept for the v3
// build); differences vs v3:
//   - the DUT is cordic_rsr_modes #(R_MAX 2, NDEC 2, SWEEPS 1, DWELL_FIXED 0) (modes_board;
//     same protection parameters as the v4p_v4 reference build).  Its ports equal those of the v3 DUT, so nothing here changes but
//     the names: event type 6 (alarm, repeated no-decision; F2) fits the 3-bit type and is named by the host
//     only; o_cmp / o_mis are held over ce = 0 clocks as in v3, so the ce_d counting is kept;
//   - the latency is variable (F3: 15, 14 or 13 clocks); cseu_run_rsr pairs inputs and outputs by o_valid
//     only and checks no latency, so it is used unchanged (scheme section 3);
//   - command engine cseu_cmd_rsr_v32 (PING version 4).
// v3 header follows for reference:
// Injection harness of the RSR v3 build (D115; scheme handed over by the analysis session, author
// 「确认转交」).  Derived from cseu_harness_rsr_v1.sv (kept for the v1 build); differences vs v1:
//   - the DUT is cordic_sin_rsr_v3_c1 #(R_MAX 1, PACK 1, LOCAL 1) (D112, D114): no sentinel or
//     heartbeat ports; o_alarm goes to RSR_STAT; ev_type is 3 bits (types 0..5, scheme v3 section 7);
//   - event FIFO entry {3'd0, cand13, 4'd0, stage4, 5'd0, type3, stamp32};
//   - the comparison / mismatch counters accumulate only in the clock after an enabled clock
//     (ce_d): the v3 DUT holds o_cmp / o_mis over ce = 0 clocks (v1 cleared them), so counting
//     every clock would count each comparison m times at RUN m > 1;
//   - command engine cseu_cmd_rsr_v3 (PING version 3, no RSR_SENT).
// v1 header follows for reference:
// Injection harness of the RSR-v1 build (spec docs/protection_prestudy/RSR_v1_工程方案_v0.md
// §3/§8).  Derived from cseu_harness_rsr.sv (v0, kept for the v0 build); differences vs v0:
//   - the DUT is cordic_sin_rsr_v1_c1 (V-B verdict + C4 heartbeat + output sentinel);
//   - RSR_STAT reply grows to 23 B (alarm, src appended; flags bit1 = event-queue overflow)
//     and a new RSR_SENT command (0x16) returns the 26-byte sentinel status block;
//   - everything else (UART, stimulus/output RAM, run controller, SEM bridge, event FIFO)
//     is unchanged.
// v0 header follows for reference:
// Injection harness of the RSR build (design note docs/protection_prestudy/RSR工程方案_v0.md
// §4/§6.2).  Derived from rtl/harness/cseu_harness.sv (frozen; not modified).  Differences:
//   - the DUT is cordic_sin_rsr_c1: the run controller gets o_ready backpressure and the
//     command engine gains the RSR_CFG / RSR_STAT / RSR_EV commands;
//   - RSR observability lives here, outside the DUT: cumulative comparison / mismatch /
//     not-ready counters (popcount of the 13-bit o_cmp / o_mis vectors), a 128-entry event
//     FIFO {stamp32, type8, stage8, cand16} and a ce counter for event stamps.  All of it is
//     cleared when a RUN starts, so RSR_STAT after a run reports that run's totals.
// One clock (100 MHz) for all of it, the DUT and the SEM controller: no clock-domain crossing.
module cseu_harness_rsr_modes #(
    parameter integer CLK_HZ    = 100_000_000,
    parameter integer BAUD_DIV  = 868,            // 100 MHz / 115200
    parameter integer QUIET_CYC = 200_000,
    parameter integer STIM_AW   = 16,
    parameter integer OUT_AW    = 16,
    parameter integer SEM_TX_AW = 11,
    parameter integer DUT_ITER    = 13,          // modes RSR kernel: NST=13
    parameter integer DUT_LATENCY = 15,          // healthy latency in ce clocks (stim lat15 image)
    parameter         VEC_ROM_FILE = "vec_rom.hex",
    parameter integer ROM_AW       = 15,
    parameter integer ROM_DEPTH    = 32768
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               uart_rx_i,
    output wire               uart_tx_o,
    // DUT (cordic_rsr_modes)
    output wire               dut_rst,
    output wire               dut_ce,
    output wire               dut_valid,
    output wire [11:0]        dut_x,
    output wire [11:0]        dut_y,
    output wire [11:0]        dut_z,
    input  wire               dut_o_ready,
    input  wire               dut_o_valid,
    input  wire [11:0]        dut_o_q0,
    input  wire [11:0]        dut_o_q1,
    output wire               dut_rsr_en,
    output wire [7:0]         dut_rsr_dwell,
    output wire               dut_rsr_clear,
    output wire [12:0]        dut_rsr_force_mask,
    output wire               dut_rsr_force_load,
    input  wire [12:0]        dut_o_mask,
    input  wire [3:0]         dut_o_pos,
    input  wire               dut_o_roving,
    input  wire [12:0]        dut_o_cmp,
    input  wire [12:0]        dut_o_mis,
    input  wire               dut_o_ev_valid,
    input  wire [2:0]         dut_o_ev_type,
    input  wire [3:0]         dut_o_ev_stage,
    input  wire [12:0]        dut_o_ev_cand,
    // RSR v3.1 alarm (held until i_clear)
    input  wire               dut_o_alarm,
    // SEM monitor and status
    output wire [7:0]         monitor_rxdata,
    input  wire               monitor_rxread,
    output wire               monitor_rxempty,
    input  wire [7:0]         monitor_txdata,
    input  wire               monitor_txwrite,
    output wire               monitor_txfull,
    input  wire [6:0]         sem_status,
    input  wire               sem_heartbeat,
    // UDP read-back (task 20261109-lab-udp1): 125 MHz Ethernet clock domain
    input  wire               eth_clk,
    input  wire               mmcm_locked,
    output wire               gmii_tx_dv,
    output wire               gmii_tx_err,
    output wire [7:0]         gmii_td
);
    assign dut_rst = rst;

    // UART
    wire       rx_v, tx_busy, tx_done, tx_send;
    wire [7:0] rx_b, tx_byte;
    uart_rx #(.DIV(BAUD_DIV)) u_rx (.clk(clk), .rst(rst), .rx(uart_rx_i), .data(rx_b), .valid(rx_v));
    uart_tx #(.DIV(BAUD_DIV)) u_tx (.clk(clk), .rst(rst), .send(tx_send), .data(tx_byte), .tx(uart_tx_o),
                                    .busy(tx_busy), .done(tx_done));

    // identity
    wire [31:0] usr_access;
    wire [56:0] dna;
    wire        dna_valid;
    cseu_id u_id (.clk(clk), .rst(rst), .usr_access(usr_access), .dna(dna), .dna_valid(dna_valid));

    // stimulus RAM: write from the command engine; read by the run controller while it runs,
    // otherwise by the command engine
    wire               stim_we;
    wire [STIM_AW-1:0] stim_waddr, stim_raddr_cmd, stim_raddr_run;
    wire [15:0]        stim_din;
    reg  [15:0]        stim_dout;
    wire               run_busy;
    (* ram_style = "block" *) reg [15:0] stim_mem [0:(1<<STIM_AW)-1];
    always @(posedge clk) begin
        if (stim_we) stim_mem[stim_waddr] <= stim_din;
        stim_dout <= stim_mem[run_busy ? stim_raddr_run : stim_raddr_cmd];
    end

    // output RAM as a true dual-port BRAM (task 20261109-lab-udp1 §1.2):
    //   port A @clk     -- run-controller writes (out_we/out_waddr) and RD_OUT reads
    //   port B @eth_clk -- UDP read-back, read-only
    wire              out_we;
    wire [OUT_AW-1:0] out_waddr, out_raddr, out_raddr_udp;
    wire [31:0]       out_din;
    reg  [31:0]       out_dout, out_dout_udp;
    wire [OUT_AW-1:0] out_addr_a = out_we ? out_waddr : out_raddr;
    (* ram_style = "block" *) reg [31:0] out_mem [0:(1<<OUT_AW)-1];
    always @(posedge clk) begin
        if (out_we) out_mem[out_addr_a] <= out_din;
        out_dout <= out_mem[out_addr_a];
    end
    always @(posedge eth_clk)
        out_dout_udp <= out_mem[out_raddr_udp];

    // run controller (o_ready backpressure, no on-chip golden check)
    wire        run_start, run_done;
    wire [15:0] run_start_addr, run_count, run_out_base, run_drain;
    wire [7:0]  run_m;
    wire [31:0] s_n_in, s_n_out, s_mismatch, s_lat_err, s_underflow, s_ce_count, s_clk_count, s_crc;
    wire        s_fifo_ovf, s_out_ovf;
    wire [OUT_AW:0] s_out_words;
    cseu_run_modes #(.STIM_AW(STIM_AW), .OUT_AW(OUT_AW), .USE_READY(1),
                      .VEC_ROM_FILE(VEC_ROM_FILE), .ROM_AW(ROM_AW), .ROM_DEPTH(ROM_DEPTH)) u_run (
        .clk(clk), .rst(rst), .start(run_start), .start_addr(run_start_addr[STIM_AW-1:0]), .count(run_count),
        .out_base(run_out_base[OUT_AW-1:0]), .m(run_m), .drain(run_drain), .busy(run_busy), .done(run_done),
        .stim_addr(stim_raddr_run), .stim_dout(stim_dout),
        .out_we(out_we), .out_addr(out_waddr), .out_din(out_din),
        .dut_ce(dut_ce), .dut_valid(dut_valid),
        .dut_x(dut_x), .dut_y(dut_y), .dut_z(dut_z), .dut_o_ready(dut_o_ready),
        .dut_o_valid(dut_o_valid), .dut_o_q0(dut_o_q0), .dut_o_q1(dut_o_q1),
        .s_n_in(s_n_in), .s_n_out(s_n_out), .s_mismatch(s_mismatch), .s_lat_err(s_lat_err),
        .s_underflow(s_underflow), .s_ce_count(s_ce_count), .s_clk_count(s_clk_count), .s_crc(s_crc),
        .s_fifo_ovf(s_fifo_ovf), .s_out_ovf(s_out_ovf), .s_out_words(s_out_words));

    // ---- RSR observability (outside the DUT): counters, ce stamp, event FIFO ----
    // cleared together with the run controller's accounting, i.e. on every RUN start
    function [3:0] pc13(input [12:0] v);
        begin
            pc13 = {3'd0, v[0]} + {3'd0, v[1]} + {3'd0, v[2]} + {3'd0, v[3]} + {3'd0, v[4]}
                 + {3'd0, v[5]} + {3'd0, v[6]} + {3'd0, v[7]} + {3'd0, v[8]} + {3'd0, v[9]}
                 + {3'd0, v[10]} + {3'd0, v[11]} + {3'd0, v[12]};
        end
    endfunction
    reg [31:0] ce_cnt, rsr_cmp_cnt, rsr_mis_cnt, rsr_notready_cnt;
    reg [31:0] ev_total;                 // every event seen (may exceed the FIFO depth)
    reg [7:0]  ev_stored;                // entries actually in the FIFO (<= 128)
    reg        ev_ovf;
    reg [63:0] ev_mem [0:127];
    // entries past ev_stored are never valid (the host reads rsr_stat().nevents of them);
    // zero them so a simulation never shifts X onto the UART line
    initial for (int i = 0; i < 128; i = i + 1) ev_mem[i] = 64'd0;
    reg [63:0] ev_dout_r;
    wire [6:0] ev_raddr_cmd;          // driven by u_cmd below; declared before first use
    wire [63:0] ev_entry = {3'd0, dut_o_ev_cand, 4'd0, dut_o_ev_stage, 5'd0, dut_o_ev_type, ce_cnt};
    reg         ce_d;                  // dut_ce one clock late: o_cmp / o_mis were updated by that edge
    always @(posedge clk) begin
        ev_dout_r <= ev_mem[ev_raddr_cmd];
        ce_d <= rst ? 1'b0 : dut_ce;
        if (rst) begin
            ce_cnt <= 0; rsr_cmp_cnt <= 0; rsr_mis_cnt <= 0; rsr_notready_cnt <= 0;
            ev_total <= 0; ev_stored <= 0; ev_ovf <= 1'b0;
        end else if (run_start) begin
            ce_cnt <= 0; rsr_cmp_cnt <= 0; rsr_mis_cnt <= 0; rsr_notready_cnt <= 0;
            ev_total <= 0; ev_stored <= 0; ev_ovf <= 1'b0;
        end else begin
            if (dut_ce) begin
                ce_cnt <= ce_cnt + 32'd1;
                rsr_notready_cnt <= rsr_notready_cnt + {31'd0, ~dut_o_ready};
            end
            // v3: o_cmp / o_mis are updated on enabled edges and HELD over ce = 0 clocks, so they
            // are counted once, in the clock after each enabled clock (ce_d).  The first clock of
            // a RUN has ce_d = 0, so values left by the previous run are not counted.
            if (ce_d) begin
                rsr_cmp_cnt <= rsr_cmp_cnt + {28'd0, pc13(dut_o_cmp)};
                rsr_mis_cnt <= rsr_mis_cnt + {28'd0, pc13(dut_o_mis)};
            end
            if (dut_o_ev_valid) begin
                ev_total <= ev_total + 32'd1;
                if (ev_stored < 8'd128) begin
                    ev_mem[ev_stored[6:0]] <= ev_entry;
                    ev_stored <= ev_stored + 8'd1;
                end else ev_ovf <= 1'b1;
            end
        end
    end

    // SEM bridge
    wire       sem_push, sem_full, sem_pop, sem_tx_ovf;
    wire [7:0] sem_byte, sem_rep_byte;
    wire [SEM_TX_AW:0] sem_level;
    wire [31:0] sem_quiet;
    cseu_sem_bridge #(.TX_AW(SEM_TX_AW)) u_sem_bridge (
        .clk(clk), .rst(rst), .cmd_push(sem_push), .cmd_byte(sem_byte), .cmd_full(sem_full),
        .rep_pop(sem_pop), .rep_byte(sem_rep_byte), .rep_level(sem_level), .quiet_cycles(sem_quiet),
        .tx_ovf(sem_tx_ovf),
        .monitor_rxdata(monitor_rxdata), .monitor_rxread(monitor_rxread), .monitor_rxempty(monitor_rxempty),
        .monitor_txdata(monitor_txdata), .monitor_txwrite(monitor_txwrite), .monitor_txfull(monitor_txfull));

    // UDP read-back transmitter (task 20261109-lab-udp1)
    wire        udp_start_t, udp_done_t;
    wire [15:0] udp_base, udp_count, udp_tag, udp_status, udp_sent_w, udp_sent_p;
    wire [47:0] net_mac;
    wire [31:0] net_ip;
    cseu_udp_tx #(.OUT_AW(OUT_AW)) u_udp_tx (
        .eth_clk(eth_clk), .rst(rst), .mmcm_locked(mmcm_locked),
        .udp_start_t(udp_start_t), .udp_base(udp_base), .udp_count(udp_count),
        .udp_tag(udp_tag), .net_mac(net_mac), .net_ip(net_ip),
        .out_raddr(out_raddr_udp), .out_rdata(out_dout_udp),
        .gmii_tx_dv(gmii_tx_dv), .gmii_tx_err(gmii_tx_err), .gmii_td(gmii_td),
        .udp_done_t(udp_done_t), .udp_status(udp_status), .udp_sent_w(udp_sent_w), .udp_sent_p(udp_sent_p));

    // command engine
    cseu_cmd_rsr_v32 #(.STIM_AW(STIM_AW), .OUT_AW(OUT_AW), .SEM_TX_AW(SEM_TX_AW), .CLK_HZ(CLK_HZ),
                   .QUIET_CYC(QUIET_CYC), .BAUD_DIV(BAUD_DIV), .ITER(8'(DUT_ITER)), .OUT_W(8'd12), .LATENCY(8'(DUT_LATENCY))) u_cmd (
        .clk(clk), .rst(rst), .rx_v(rx_v), .rx_b(rx_b),
        .tx_send(tx_send), .tx_byte(tx_byte), .tx_busy(tx_busy), .tx_done(tx_done),
        .stim_we(stim_we), .stim_waddr(stim_waddr), .stim_din(stim_din), .stim_raddr(stim_raddr_cmd),
        .stim_dout(stim_dout), .out_raddr(out_raddr), .out_dout(out_dout),
        .run_start(run_start), .run_start_addr(run_start_addr), .run_count(run_count),
        .run_out_base(run_out_base), .run_drain(run_drain), .run_m(run_m), .run_busy(run_busy),
        .run_done(run_done), .s_n_in(s_n_in), .s_n_out(s_n_out), .s_mismatch(s_mismatch),
        .s_lat_err(s_lat_err), .s_underflow(s_underflow), .s_ce_count(s_ce_count), .s_clk_count(s_clk_count),
        .s_crc(s_crc), .s_fifo_ovf(s_fifo_ovf), .s_out_ovf(s_out_ovf), .s_out_words(s_out_words),
        .sem_push(sem_push), .sem_byte(sem_byte), .sem_full(sem_full), .sem_pop(sem_pop),
        .sem_rep_byte(sem_rep_byte), .sem_level(sem_level), .sem_quiet(sem_quiet), .sem_tx_ovf(sem_tx_ovf),
        .sem_status(sem_status), .sem_heartbeat(sem_heartbeat),
        .usr_access(usr_access), .dna(dna), .dna_valid(dna_valid),
        .udp_start_t(udp_start_t), .udp_base(udp_base), .udp_count(udp_count),
        .udp_tag(udp_tag), .net_mac(net_mac), .net_ip(net_ip),
        .udp_done_t(udp_done_t), .udp_status(udp_status), .udp_sent_w(udp_sent_w), .udp_sent_p(udp_sent_p),
        .rsr_en(dut_rsr_en), .rsr_dwell(dut_rsr_dwell), .rsr_force_mask(dut_rsr_force_mask),
        .rsr_clear(dut_rsr_clear), .rsr_force_load(dut_rsr_force_load),
        .rsr_mask(dut_o_mask), .rsr_pos(dut_o_pos), .rsr_roving(dut_o_roving),
        .rsr_cmp(rsr_cmp_cnt), .rsr_mis(rsr_mis_cnt), .rsr_notready(rsr_notready_cnt),
        .rsr_ev_count(ev_total), .rsr_ev_ovf(ev_ovf),
        .ev_raddr(ev_raddr_cmd), .ev_dout(ev_dout_r),
        .rsr_alarm(dut_o_alarm));
endmodule

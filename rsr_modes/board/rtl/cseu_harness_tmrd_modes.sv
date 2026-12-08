`timescale 1ns/1ps
// Injection harness, TMR-D multi-mode variant (modes_board task).  Derived from
// xidian-cordic-seu-export/rtl/harness/cseu_harness_tmrd.sv (frozen; not modified).
// Same changes as cseu_harness_unp_modes plus the observer plumbing: dut_obs_clr
// (the RUN-accepted pulse, one clock) goes to u_obs inside the diagnostic DUT, and
// the observer's flags/counters come back to cseu_cmd_tmrd for the TMR_STAT reply.
module cseu_harness_tmrd_modes #(
    parameter integer CLK_HZ    = 100_000_000,
    parameter integer BAUD_DIV  = 868,            // 100 MHz / 115200
    parameter integer QUIET_CYC = 200_000,
    parameter integer STIM_AW   = 16,
    parameter integer OUT_AW    = 16,
    parameter integer SEM_TX_AW = 11,
    parameter integer DUT_ITER    = 12,          // reported iteration count (modes kernels: NST=12)
    parameter integer DUT_LATENCY = 14,          // modes kernels latency in ce clocks
    parameter         USE_READY   = 0,
    parameter         VEC_ROM_FILE = "vec_rom.hex",
    parameter integer ROM_AW       = 15,
    parameter integer ROM_DEPTH    = 32768
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               uart_rx_i,
    output wire               uart_tx_o,
    // DUT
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
    // SEM monitor and status
    output wire [7:0]         monitor_rxdata,
    input  wire               monitor_rxread,
    output wire               monitor_rxempty,
    // TMR-D observer (u_obs inside the diagnostic DUT)
    output wire               dut_obs_clr,
    input  wire [13:0]        dut_obs_flags,
    input  wire [31:0]        dut_obs_dis,
    input  wire [31:0]        dut_obs_obs,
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
    // Port A shares one address between its write and read sides, so the address is
    // muxed: a write presents out_waddr, a read presents out_raddr.  Writes (run
    // controller, only while a RUN command is in flight) and RD_OUT reads (command
    // engine, which is parked in E_RUN for the whole run) can never coincide, so the
    // mux never selects the wrong side.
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

    // run controller
    wire        run_start, run_done;
    wire [15:0] run_start_addr, run_count, run_out_base, run_drain;
    wire [7:0]  run_m;
    wire [31:0] s_n_in, s_n_out, s_mismatch, s_lat_err, s_underflow, s_ce_count, s_clk_count, s_crc;
    wire        s_fifo_ovf, s_out_ovf;
    wire [OUT_AW:0] s_out_words;
    cseu_run_modes #(.STIM_AW(STIM_AW), .OUT_AW(OUT_AW), .USE_READY(USE_READY),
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
    assign dut_obs_clr = run_start;      // RUN accepted -> clear the observer for the new run
    cseu_cmd_tmrd #(.STIM_AW(STIM_AW), .OUT_AW(OUT_AW), .SEM_TX_AW(SEM_TX_AW), .CLK_HZ(CLK_HZ),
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
        .tmr_flags(dut_obs_flags), .tmr_dis(dut_obs_dis), .tmr_obs(dut_obs_obs));
endmodule

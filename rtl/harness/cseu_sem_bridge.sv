`timescale 1ns/1ps
// SEM monitor bridge of the injection harness (plan V2 §2.3).  Replaces taes' sem_monitor_bridge
// (16-byte reply, 64-byte unsolicited buffer) with two plain FIFOs so that no SEM output is lost:
//   rx FIFO (64 B)   command engine -> SEM monitor receive side (monitor_rxdata/rxread/rxempty)
//   tx FIFO (2 KiB)  SEM monitor transmit side (monitor_txdata/txwrite/txfull) -> command engine
// Everything the SEM prints, solicited or not, waits in the tx FIFO until the host drains it.
// quiet_cycles counts clocks since the SEM last wrote a byte (saturating), for the command engine's
// "reply complete" rule.
module cseu_sem_bridge #(
    parameter integer TX_AW = 11
) (
    input  wire        clk,
    input  wire        rst,
    // command engine side
    input  wire        cmd_push,
    input  wire [7:0]  cmd_byte,
    output wire        cmd_full,
    input  wire        rep_pop,
    output wire [7:0]  rep_byte,
    output wire [TX_AW:0] rep_level,
    output reg  [31:0] quiet_cycles,
    output reg         tx_ovf,                 // sticky: SEM wrote while full (should never happen)
    // SEM monitor interface
    output wire [7:0]  monitor_rxdata,
    input  wire        monitor_rxread,
    output wire        monitor_rxempty,
    input  wire [7:0]  monitor_txdata,
    input  wire        monitor_txwrite,
    output wire        monitor_txfull
);
    // rx FIFO, first-word-fall-through
    reg [7:0] rxm [0:63];
    reg [6:0] rx_wr, rx_rd;
    assign monitor_rxempty = (rx_wr == rx_rd);
    assign cmd_full        = (rx_wr - rx_rd) == 7'd64;
    assign monitor_rxdata  = rxm[rx_rd[5:0]];

    // tx FIFO, first-word-fall-through (distributed read keeps the engine simple)
    reg [7:0] txm [0:(1<<TX_AW)-1];
    reg [TX_AW:0] tx_wr, tx_rd;
    assign rep_level      = tx_wr - tx_rd;
    assign monitor_txfull = (rep_level == (1 << TX_AW));
    assign rep_byte       = txm[tx_rd[TX_AW-1:0]];

    always @(posedge clk) begin
        if (rst) begin
            rx_wr <= 0; rx_rd <= 0; tx_wr <= 0; tx_rd <= 0;
            quiet_cycles <= 32'hFFFFFFFF; tx_ovf <= 1'b0;
        end else begin
            if (cmd_push && !cmd_full) begin
                rxm[rx_wr[5:0]] <= cmd_byte;
                rx_wr <= rx_wr + 1'b1;
            end
            if (monitor_rxread && !monitor_rxempty) rx_rd <= rx_rd + 1'b1;
            if (monitor_txwrite) begin
                quiet_cycles <= 32'd0;
                if (monitor_txfull) tx_ovf <= 1'b1;
                else begin
                    txm[tx_wr[TX_AW-1:0]] <= monitor_txdata;
                    tx_wr <= tx_wr + 1'b1;
                end
            end else if (quiet_cycles != 32'hFFFFFFFF) begin
                quiet_cycles <= quiet_cycles + 1;
            end
            if (rep_pop && rep_level != 0) tx_rd <= tx_rd + 1'b1;
        end
    end
endmodule

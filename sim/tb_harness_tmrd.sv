`timescale 1ns/1ps
// End-to-end testbench of the TMR-D diagnostic board top (task 20261121-tmr-d1):
// host requests (requests.txt, written by sim/harness_tmrd_check.py with host/cseu/proto.py)
// go in on the UART line one at a time; every reply byte is written to replies.hex for
// harness_tmrd_check.py to decode and check against the model.
// Same structure as sim/tb_harness_tmr.sv except the top: cseu_tmrd_top.  The SEM controller
// is the behavioural stub sim/stubs/sem_wrapper_stub.sv.
// requests.txt: one request per line, "<n> <b0> <b1> ..." in hex.  A line with n = 0 is a
// testbench directive, not a request: the following byte 'F' (0x46) forces
// dut.u_harness.run_busy high (to cover the TMR_STAT run-busy NAK deterministically) and
// 'R' (0x52) releases it; 'X' (0x58) forces a single-domain fault (stage-3 domain-0
// x_out = domain-1 x_out ^ bit, masked by the voter, flag bit 4 expected) and 'Y' (0x59)
// releases it.  Directives produce no reply.
module tb_harness_tmrd;
    localparam integer DIV = 8;                 // clocks per UART bit (board: 868)
    reg clk = 0;
    always #5 clk = ~clk;
    reg  rx_line = 1'b1;                        // host -> board
    wire tx_line;                               // board -> host

    cseu_tmrd_top #(.BAUD_DIV(DIV), .QUIET_CYC(4000), .GOLDEN_FILE("c1_expected.hex")) dut (
        .sysclk(clk), .uart_rx_i(rx_line), .uart_tx_o(tx_line));

    task automatic send_byte(input [7:0] b);
        integer i;
        begin
            rx_line = 1'b0; repeat (DIV) @(posedge clk);
            for (i = 0; i < 8; i = i + 1) begin rx_line = b[i]; repeat (DIV) @(posedge clk); end
            rx_line = 1'b1; repeat (DIV) @(posedge clk);
        end
    endtask

    // receiver: sample in the middle of each bit
    integer fo, n_rx;
    reg [7:0] rb;
    reg [7:0] hdr [0:5];
    integer   want, got;                        // bytes of the reply in progress
    event     reply_end;
    initial begin
        fo = $fopen("replies.hex", "w");
        n_rx = 0; got = 0; want = 7;
        forever begin
            @(negedge tx_line);
            repeat (DIV / 2) @(posedge clk);
            repeat (DIV) @(posedge clk);
            for (int i = 0; i < 8; i++) begin rb[i] = tx_line; repeat (DIV) @(posedge clk); end
            $fdisplay(fo, "%02x", rb);
            if (got < 6) hdr[got] = rb;
            got = got + 1;
            if (got == 6) want = 7 + {hdr[5], hdr[4]};
            if (got == want) begin got = 0; want = 7; -> reply_end; end
            n_rx = n_rx + 1;
        end
    end

    integer fi, n, b, k, nreq, code;
    reg [7:0] req [0:65535+8];
    initial begin
        fi = $fopen("requests.txt", "r");
        if (fi == 0) begin $display("TB_HARNESS FAIL no requests.txt"); $finish; end
        repeat (40000) @(posedge clk);          // power-on reset (2^15 clocks) and SEM stub start
        nreq = 0;
        while (!$feof(fi)) begin
            code = $fscanf(fi, "%h", n);
            if (code != 1) break;
            if (n == 0) begin                   // directive: 'F' force run_busy, 'R' release
                code = $fscanf(fi, "%h", b);
                if (b == "F") force dut.u_harness.run_busy = 1'b1;
                else if (b == "R") release dut.u_harness.run_busy;
                else if (b == "X") force dut.u_dut.u_tmr.gen_dom[0].gen_st[3].u_iter.x_out =
                        dut.u_dut.u_tmr.gen_dom[1].gen_st[3].u_iter.x_out ^ (19'h1 << 5);
                else if (b == "Y") release dut.u_dut.u_tmr.gen_dom[0].gen_st[3].u_iter.x_out;
                else $display("TB_HARNESS FAIL unknown directive %02x", b);
            end else begin
                for (k = 0; k < n; k = k + 1) begin code = $fscanf(fi, "%h", b); req[k] = b; end
                fork
                    begin
                        for (k = 0; k < n; k = k + 1) send_byte(req[k]);
                    end
                join
                fork : wait_reply
                    @(reply_end) disable wait_reply;
                    begin repeat (20_000_000) @(posedge clk); $display("TB_HARNESS FAIL no reply to request %0d", nreq); $finish; end
                join
                nreq = nreq + 1;
                repeat (50) @(posedge clk);
            end
        end
        $fclose(fo);
        $display("TB_HARNESS DONE requests=%0d reply_bytes=%0d", nreq, n_rx);
        $finish;
    end
endmodule

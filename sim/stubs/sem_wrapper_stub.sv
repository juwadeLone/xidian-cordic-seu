`timescale 1ns/1ps
// SIMULATION ONLY: behavioural stand-in for rtl/harness/sem_wrapper.v (SEM 4.1 cannot be simulated
// here).  It checks the harness plumbing, not SEM behaviour: same ports, a monitor that echoes the
// command characters and answers I / O / S / N with short PG036-like text, status pins that follow
// (initialization -> observation; I -> idle; N -> injection pulse; O after N -> a correction report
// naming the injected frame).
module sem_wrapper (
    input         icap_clk,
    input         icap_resetn,
    output reg    status_heartbeat,
    output reg    status_initialization,
    output reg    status_observation,
    output reg    status_correction,
    output reg    status_classification,
    output reg    status_injection,
    output        status_essential,
    output        status_uncorrectable,
    output        status_idle,
    output        icap_request,
    output        icap_grant,
    output reg [7:0] monitor_txdata,
    output reg    monitor_txwrite,
    input         monitor_txfull,
    input  [7:0]  monitor_rxdata,
    output reg    monitor_rxread,
    input         monitor_rxempty
);
    assign status_essential = 1'b0;
    assign status_uncorrectable = 1'b0;
    assign status_idle = ~(status_initialization | status_observation | status_correction |
                           status_classification | status_injection);
    assign icap_request = 1'b0;
    assign icap_grant = 1'b1;

    localparam [7:0] CR = 8'h0D, LF = 8'h0A;
    byte    outq[$];
    byte    line[$];
    byte    la[$];                                // address digits of the last N command
    integer t, hb, pace, inj;

    // xsim 2018.3 crashed on string arguments of tasks: text goes in as a packed literal,
    // right-justified, leading zero bytes skipped; "~" stands for CR LF.
    task automatic say(input [8*48-1:0] s);
        integer i;
        reg started;
        begin
            started = 0;
            for (i = 47; i >= 0; i = i - 1)
                if (started || s[8*i +: 8] != 8'h00) begin
                    started = 1;
                    if (s[8*i +: 8] == "~") begin outq.push_back(CR); outq.push_back(LF); end
                    else outq.push_back(s[8*i +: 8]);
                end
        end
    endtask

    function automatic bit line_is(input [7:0] c);
        return line.size() == 1 && line[0] == c;
    endfunction

    always @(posedge icap_clk) begin
        monitor_txwrite <= 1'b0;
        monitor_rxread  <= 1'b0;
        status_heartbeat <= 1'b0;
        if (!icap_resetn) begin
            t <= 0; hb <= 0; pace <= 0; inj <= 0;
            status_initialization <= 1'b1; status_observation <= 1'b0; status_correction <= 1'b0;
            status_classification <= 1'b0; status_injection <= 1'b0;
            outq.delete(); line.delete(); la.delete();
        end else begin
            t <= t + 1;
            if (status_initialization && t == 200) begin
                status_initialization <= 1'b0; status_observation <= 1'b1;
                say("SEM_SIM~O> ");
            end
            if (status_observation) begin
                hb <= hb + 1;
                if (hb % 1000 == 999) status_heartbeat <= 1'b1;
            end
            if (inj != 0) begin
                inj <= inj - 1;
                if (inj == 1) begin status_injection <= 1'b0; say("SC 10~SC 00~I> "); end
            end
            // receive one command character per clock, echo it, act on CR
            if (!monitor_rxempty && !monitor_rxread) begin
                monitor_rxread <= 1'b1;
                if (monitor_rxdata == CR) begin
                    say("~");
                    if (line_is("I")) begin
                        status_observation <= 1'b0; say("I> ");
                    end else if (line_is("O")) begin
                        status_observation <= 1'b1;
                        if (la.size() != 0) begin
                            say("SC 20~FC 40~LA ");
                            foreach (la[i]) outq.push_back(la[i]);
                            la.delete();
                            say("~SC 08~");
                        end
                        say("O> ");
                    end else if (line_is("S")) begin
                        if (status_observation) say("SC 08~FS 04~O> ");
                        else                    say("SC 00~FS 04~I> ");
                    end else if (line.size() == 12 && line[0] == "N" && line[1] == " ") begin
                        if (status_observation) say("?~O> ");
                        else begin
                            status_injection <= 1'b1; inj <= 50;
                            la.delete();
                            for (int i = 4; i < 12; i++) la.push_back(line[i]);   // C0 + 8 address digits
                        end
                    end else say("?~");
                    line.delete();
                end else begin
                    line.push_back(monitor_rxdata);
                    outq.push_back(monitor_rxdata);        // echo
                end
            end
            // emit one character every 4 clocks
            pace <= (pace == 3) ? 0 : pace + 1;
            if (pace == 0 && outq.size() != 0 && !monitor_txfull) begin
                monitor_txdata  <= outq.pop_front();
                monitor_txwrite <= 1'b1;
            end
        end
    end
endmodule

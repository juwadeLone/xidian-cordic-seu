`timescale 1ns/1ps
// Build and board identity for every reply that asks for it (plan V2 stage 1 item 4; D007):
//   USR_ACCESS  the 32-bit value the bitstream carries (BITSTREAM.CONFIG.USR_ACCESS, set by the build)
//   DNA         the 57-bit device DNA, read once after reset through DNA_PORT
// The DNA read: one READ clock loads the shift register, then 56 SHIFT clocks move it out MSB first
// (UG470).  DNA_PORT's clock runs at most at 100 MHz; this module is clocked at 100 MHz.
module cseu_id (
    input  wire        clk,
    input  wire        rst,
    output wire [31:0] usr_access,
    output reg  [56:0] dna,
    output reg         dna_valid
);
    wire cfgclk_unused, datavalid_unused;
`ifdef CSEU_SIM
    // the simulation model of USR_ACCESSE2 drives Z (no bitstream); a fixed value stands in
    assign usr_access = 32'hC5E0_0000;
    assign cfgclk_unused = 1'b0;
    assign datavalid_unused = 1'b0;
`else
    USR_ACCESSE2 u_usr (.CFGCLK(cfgclk_unused), .DATA(usr_access), .DATAVALID(datavalid_unused));
`endif

    reg        dna_read, dna_shift;
    wire       dna_dout;
    reg  [6:0] n;
    DNA_PORT #(.SIM_DNA_VALUE(57'h0A16872204AE127)) u_dna (
        .DOUT(dna_dout), .CLK(clk), .DIN(1'b0), .READ(dna_read), .SHIFT(dna_shift));

    // 0: idle after reset, 1: READ high, 2..: shift
    always @(posedge clk) begin
        if (rst) begin
            dna_read <= 1'b0; dna_shift <= 1'b0; n <= 7'd0; dna_valid <= 1'b0; dna <= 57'd0;
        end else if (!dna_valid) begin
            if (n == 7'd0) begin
                dna_read <= 1'b1; n <= 7'd1;
            end else if (n == 7'd1) begin
                dna_read <= 1'b0; dna_shift <= 1'b1; n <= 7'd2;
            end else begin
                // DOUT shows the current MSB; capture before each shift
                dna <= {dna[55:0], dna_dout};
                if (n == 7'd58) begin
                    dna_shift <= 1'b0; dna_valid <= 1'b1;
                end
                n <= n + 7'd1;
            end
        end
    end
endmodule

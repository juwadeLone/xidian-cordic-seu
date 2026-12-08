`timescale 1ns/1ps
// TMR six-mode partitioned-TMR kernel testbench (task 20261206-lab-rsr-modes-tmr, H1/H2).
// Copy of rsr_modes/sim/tb_unprot_modes.sv with the DUT swapped to cordic_tmr_modes
// and an added read-only latency counter: ce cycles from the first accepted input
// (i_valid && o_ready && ce) to the first o_valid, printed as lat=<n> in the verdict.
// Plusargs: VEC_DIR=<dir> NVEC=<n> OOR=<0|1>
module tb_tmr_modes #(parameter string MODE = "CR", parameter integer TRIM = 0);
    reg         clk = 1'b0;
    always #5 clk = ~clk;

    reg         rst, ce, i_valid;
    reg  [11:0] i_x, i_y, i_z;
    wire               o_ready, o_valid;
    wire signed [11:0] o_q0, o_q1;

    cordic_tmr_modes #(.MODE({MODE[0], MODE[1]}), .TRIM(TRIM)) dut (
        .clk(clk), .rst(rst), .ce(ce),
        .i_valid(i_valid), .i_x(i_x), .i_y(i_y), .i_z(i_z),
        .o_ready(o_ready), .o_valid(o_valid),
        .o_q0(o_q0), .o_q1(o_q1)
    );

    string vec_dir;
    integer nvec = 4096, noor = 0, use_oor = 0, nin = 0;
    reg [11:0] vx [0:65535], vy [0:65535], vz [0:65535];
    reg [11:0] ox [0:65535], oy [0:65535], oz [0:65535];
    reg [11:0] ref0 [0:65535], ref1 [0:65535];
    reg [11:0] oref0 [0:65535], oref1 [0:65535];
    integer    in_fifo [0:131071];
    integer    total_errs = 0;
    integer    lim;
    // latency counter (read-only; does not affect the comparison)
    integer    ce_cnt = 0, first_acc_ce = -1, lat_ce = -1;
    always @(posedge clk) if (ce) ce_cnt = ce_cnt + 1;

    function integer is_blank(input string s);
        integer i, b;
        begin
            b = 1;
            for (i = 0; i < s.len(); i = i + 1) begin
                if (s[i] != " " && s[i] != "\t" && s[i] != "\n" && s[i] != "\r") b = 0;
            end
            is_blank = b;
        end
    endfunction

    task do_reset();
        begin
            @(negedge clk);
            rst = 1'b1; ce = 1'b1; i_valid = 1'b0;
            i_x = 12'd0; i_y = 12'd0; i_z = 12'd0;
            repeat (3) @(posedge clk);
            @(negedge clk);
            rst = 1'b0;
        end
    endtask

    task load_vectors(input string path, input bit is_oor, output integer cnt);
        integer fd, a, b, c, i, rc, perrs;
        string line;
        begin
            cnt = 0; perrs = 0; fd = $fopen(path, "r");
            if (fd == 0) begin $display("[FAIL] cannot open %0s", path); $finish(1); end
            i = 0;
            while ($fgets(line, fd)) begin
                if (!is_blank(line)) begin
                    rc = $sscanf(line, "%h %h %h", a, b, c);
                    if (rc != 3) begin
                        perrs = perrs + 1;
                    end else if (i < 65536) begin
                        if (is_oor) begin ox[i]=a[11:0]; oy[i]=b[11:0]; oz[i]=c[11:0]; end
                        else begin vx[i]=a[11:0]; vy[i]=b[11:0]; vz[i]=c[11:0]; end
                        i = i + 1;
                    end else begin
                        perrs = perrs + 1;
                    end
                end
            end
            $fclose(fd); cnt = i;
            if ((cnt == 0) || (perrs > 0)) begin
                $display("[FAIL] load_vectors %0s cnt=%0d parse_errs=%0d", path, cnt, perrs);
                $finish(1);
            end
        end
    endtask

    task load_ref12(input string tag, input bit is_oor, input integer exp_cnt);
        integer fd, a, b, i, rc, perrs;
        string p, line;
        begin
            p = {vec_dir, "/", tag, "_refq_12.hex"};
            fd = $fopen(p, "r");
            if (fd == 0) begin $display("[FAIL] cannot open %0s", p); $finish(1); end
            i = 0; perrs = 0;
            while ($fgets(line, fd)) begin
                if (!is_blank(line)) begin
                    rc = $sscanf(line, "%h %h", a, b);
                    if (rc != 2) begin
                        perrs = perrs + 1;
                    end else if (i < 65536) begin
                        if (is_oor) begin oref0[i]=a[11:0]; oref1[i]=b[11:0]; end
                        else begin ref0[i]=a[11:0]; ref1[i]=b[11:0]; end
                        i = i + 1;
                    end else begin
                        perrs = perrs + 1;
                    end
                end
            end
            $fclose(fd);
            if ((i != exp_cnt) || (perrs > 0)) begin
                $display("[FAIL] load_ref12 %0s rows=%0d exp=%0d parse_errs=%0d", p, i, exp_cnt, perrs);
                $finish(1);
            end
        end
    endtask

    task set_pop(input integer is_oor_v, input integer wr_v, input string tag_v,
                 inout integer errs, inout integer n_out, inout integer rd, inout integer extra_out);
        reg [11:0] e0, e1;
        begin
            if (o_valid) begin
                if (lat_ce < 0 && first_acc_ce >= 0) lat_ce = ce_cnt - first_acc_ce;
                if (rd < wr_v) begin
                    if (is_oor_v) begin e0=oref0[in_fifo[rd]]; e1=oref1[in_fifo[rd]]; end
                    else begin e0=ref0[in_fifo[rd]]; e1=ref1[in_fifo[rd]]; end
                    if ((o_q0 !== $signed(e0[11:0])) || (o_q1 !== $signed(e1[11:0]))) begin
                        if (errs < 8) $display("  [ERR] %0s n=%0d got(q0=%03h q1=%03h) exp(q0=%03h q1=%03h)",
                            tag_v, n_out, o_q0, o_q1, e0, e1);
                        errs = errs + 1;
                    end
                    n_out = n_out + 1; rd = rd + 1;
                end else begin
                    extra_out = extra_out + 1;
                end
            end
        end
    endtask

    task run_set(input string tag, input bit is_oor, input integer lim_v, input integer file_nvec);
        integer idx, wr, rd, cyc, errs, n_out, extra_out, drain_err, ok;
        begin
            do_reset();
            wr = 0; rd = 0; errs = 0; n_out = 0; idx = 0; extra_out = 0; drain_err = 0;
            for (cyc = 0; cyc < lim_v + 64; cyc = cyc + 1) begin
                if (idx >= lim_v) break;
                @(negedge clk);
                ce = 1'b1;
                i_valid = (idx < lim_v) ? 1'b1 : 1'b0;
                if (is_oor) begin i_x=ox[idx]; i_y=oy[idx]; i_z=oz[idx]; end
                else begin i_x=vx[idx]; i_y=vy[idx]; i_z=vz[idx]; end
                #1;
                if (i_valid && o_ready && idx < lim_v) begin
                    if (first_acc_ce < 0) first_acc_ce = ce_cnt;
                    in_fifo[wr] = idx; wr = wr + 1; idx = idx + 1;
                end
                @(posedge clk); #1;
                set_pop(is_oor, wr, tag, errs, n_out, rd, extra_out);
            end
            // drain remaining outputs with i_valid = 0, then 16 watch cycles
            for (cyc = 0; cyc < 256 && rd < wr; cyc = cyc + 1) begin
                @(negedge clk);
                ce = 1'b1; i_valid = 1'b0;
                @(posedge clk); #1;
                set_pop(is_oor, wr, tag, errs, n_out, rd, extra_out);
            end
            for (cyc = 0; cyc < 16; cyc = cyc + 1) begin
                @(negedge clk);
                ce = 1'b1; i_valid = 1'b0;
                @(posedge clk); #1;
                set_pop(is_oor, wr, tag, errs, n_out, rd, extra_out);
            end
            if (rd < wr) drain_err = 1;
            ok = (lim_v > 0) && (wr == lim_v) && (n_out == lim_v) && (extra_out == 0) &&
                 (drain_err == 0) && (errs == 0);
            $display("  [%0s] TMR mode=%0s tag=%0s fvec=%0d lim=%0d wr=%0d nout=%0d extra=%0d drain_err=%0d errs=%0d",
                     ok ? "PASS" : "FAIL", MODE, tag, file_nvec, lim_v, wr, n_out, extra_out, drain_err, errs);
            total_errs = total_errs + errs;
            if (!ok && (errs == 0)) total_errs = total_errs + 1;
        end
    endtask

    initial begin
        vec_dir = "rsr_modes/sim/vectors_modes";
        if (!$value$plusargs("VEC_DIR=%s", vec_dir)) vec_dir = "rsr_modes/sim/vectors_modes";
        if (!$value$plusargs("NVEC=%d", nvec)) nvec = 4096;
        if (!$value$plusargs("OOR=%d", use_oor)) use_oor = 0;

        $display("========================================================================");
        $display("  RSR six-mode TMR kernel XSIM  MODE=%0s", MODE);
        $display("========================================================================");

        load_vectors({vec_dir, "/", MODE, "_in.txt"}, 0, nin);
        load_ref12(MODE, 0, nin);
        lim = (nvec == 0) ? nin : ((nvec < nin) ? nvec : nin);
        run_set("IN", 0, lim, nin);
        if (use_oor && (MODE == "CV" || MODE == "LV" || MODE == "HV")) begin
            load_vectors({vec_dir, "/", MODE, "OOR_in.txt"}, 1, noor);
            load_ref12({MODE, "OOR"}, 1, noor);
            lim = (nvec == 0) ? noor : ((nvec < noor) ? nvec : noor);
            run_set("OOR", 1, lim, noor);
        end

        if (lat_ce < 0) lat_ce = -1;
        if (total_errs == 0)
            $display("TB_TMR_MODES MODE=%0s PASS lat=%0d (0 errors)", MODE, lat_ce);
        else begin
            $display("TB_TMR_MODES MODE=%0s FAIL lat=%0d total_errs=%0d", MODE, lat_ce, total_errs);
            $finish(1);
        end
        $finish;
    end
endmodule

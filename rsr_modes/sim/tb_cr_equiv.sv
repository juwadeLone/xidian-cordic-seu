`timescale 1ns/1ps
// P2 CR equivalence testbench: same stimulus drives the new six-mode kernel
// (MODE="CR", i_z <- v4 i_phase, i_x/i_y <- 0) and the v4 original
// cordic_sin_rsr_v4p_v4 (compiled into library v4lib).  Every cycle the two
// DUTs must agree on o_ready, o_valid, o_q0<->o_sin, o_q1==0, o_mask, o_pos,
// o_cpos, o_roving, o_alarm, o_alarm_why, o_coll, o_mis.
// Plusargs: VEC_DIR=<v4 vectors_v2 dir> NRAND=<cycles> SEED=<s>
//           FAULT_CYC=<n>  (A3n self-proof: flip one Rz[3] bit of dut_new for 20 cycles)
module tb_cr_equiv;
    reg         clk = 1'b0;
    always #5 clk = ~clk;

    reg         rst, ce, i_valid, i_rsr_en, i_clear, i_force_load;
    reg  [11:0] i_phase;
    reg  [7:0]  i_dwell;
    reg  [12:0] i_force_mask;
    wire [11:0] zero12 = 12'd0;

    // v4 original (library v4lib)
    wire               v_ready, v_valid, v_rov, v_alarm, v_coll, v_mis;
    wire signed [11:0] v_sin;
    wire [12:0]        v_mask;
    wire [3:0]         v_pos, v_cpos;
    wire [1:0]         v_why;
    cordic_sin_rsr_v4p_v4 #(
        .R_MAX(2), .STOP_AT_RMAX(0), .SWEEPS(1), .NDEC(2), .DWELL_FIXED(0)
    ) dut_v4 (
        .clk(clk), .rst(rst), .ce(ce),
        .i_valid(i_valid), .i_phase(i_phase),
        .o_ready(v_ready), .o_valid(v_valid), .o_sin(v_sin),
        .i_rsr_en(i_rsr_en), .i_dwell(i_dwell), .i_clear(i_clear),
        .i_force_mask(i_force_mask), .i_force_load(i_force_load),
        .o_mask(v_mask), .o_pos(v_pos), .o_cpos(v_cpos),
        .o_roving(v_rov), .o_alarm(v_alarm), .o_alarm_why(v_why),
        .o_coll(v_coll), .o_mis(v_mis)
    );

    // new six-mode kernel, CR
    wire               n_ready, n_valid, n_rov, n_alarm, n_coll, n_mis;
    wire signed [11:0] n_q0, n_q1;
    wire [12:0]        n_mask;
    wire [3:0]         n_pos, n_cpos;
    wire [1:0]         n_why;
    cordic_rsr_modes #(
        .R_MAX(2), .STOP_AT_RMAX(0), .SWEEPS(1), .NDEC(2), .DWELL_FIXED(0), .MODE("CR")
    ) dut_new (
        .clk(clk), .rst(rst), .ce(ce),
        .i_valid(i_valid), .i_x(zero12), .i_y(zero12), .i_z(i_phase),
        .o_ready(n_ready), .o_valid(n_valid), .o_q0(n_q0), .o_q1(n_q1),
        .i_rsr_en(i_rsr_en), .i_dwell(i_dwell), .i_clear(i_clear),
        .i_force_mask(i_force_mask), .i_force_load(i_force_load),
        .o_mask(n_mask), .o_pos(n_pos), .o_cpos(n_cpos),
        .o_roving(n_rov), .o_alarm(n_alarm), .o_alarm_why(n_why),
        .o_coll(n_coll), .o_mis(n_mis)
    );

    string vec_dir;
    integer nrand = 20000, seed = 20261205, fault_cyc = -1;
    integer total_errs = 0;
    integer mis_cnt [0:11];   // per compared quantity
    integer part_errs;
    integer pre_errs = 0, win_errs = 0, post_errs = 0, scen_errs = 0;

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

    // 92 masks: popcount(mask) <= 2 over 13 bits
    reg [12:0] mask92 [0:91];
    integer    nmask92;
    initial begin
        nmask92 = 0;
        for (int m = 0; m < 8192; m = m + 1) begin
            integer pc;
            pc = 0;
            for (int b = 0; b < 13; b = b + 1) pc = pc + m[b];
            if (pc <= 2) begin mask92[nmask92] = m[12:0]; nmask92 = nmask92 + 1; end
        end
        if (nmask92 != 92) begin $display("[FAIL] mask92 count %0d", nmask92); $finish(1); end
    end

    task do_reset(input reg en_v, input reg [7:0] dw_v);
        begin
            @(negedge clk);
            rst          = 1'b1;
            ce           = 1'b1;
            i_valid      = 1'b0;
            i_phase      = 12'd0;
            i_rsr_en     = en_v;
            i_dwell      = dw_v;
            i_clear      = 1'b0;
            i_force_load = 1'b0;
            i_force_mask = 13'd0;
            repeat (3) @(posedge clk);
            @(negedge clk);
            rst = 1'b0;
        end
    endtask

    // compare all cycle-aligned outputs; idx: 0 rdy 1 vld 2 q0 3 q1zero 4 mask 5 pos
    // 6 cpos 7 rov 8 alm 9 why 10 coll 11 mis
    task cmp_post(input string label, input integer cyc);
        begin
            #1;
            if (n_valid !== v_valid) begin mis_cnt[1]=mis_cnt[1]+1; part_errs=part_errs+1;
                if (part_errs < 8) $display("  [ERR] %0s cyc=%0d valid n=%b v=%b", label, cyc, n_valid, v_valid); end
            if (n_valid && (n_q0 !== v_sin)) begin mis_cnt[2]=mis_cnt[2]+1; part_errs=part_errs+1;
                if (part_errs < 8) $display("  [ERR] %0s cyc=%0d q0 n=%03h v=%03h", label, cyc, n_q0, v_sin); end
            if (n_valid && (n_q1 !== 12'sd0)) begin mis_cnt[3]=mis_cnt[3]+1; part_errs=part_errs+1;
                if (part_errs < 8) $display("  [ERR] %0s cyc=%0d q1 n=%03h exp=000", label, cyc, n_q1); end
            if (n_mask !== v_mask) begin mis_cnt[4]=mis_cnt[4]+1; part_errs=part_errs+1;
                if (part_errs < 8) $display("  [ERR] %0s cyc=%0d mask n=%04h v=%04h", label, cyc, n_mask, v_mask); end
            if (n_pos !== v_pos) begin mis_cnt[5]=mis_cnt[5]+1; part_errs=part_errs+1;
                if (part_errs < 8) $display("  [ERR] %0s cyc=%0d pos n=%0h v=%0h", label, cyc, n_pos, v_pos); end
            if (n_cpos !== v_cpos) begin mis_cnt[6]=mis_cnt[6]+1; part_errs=part_errs+1;
                if (part_errs < 8) $display("  [ERR] %0s cyc=%0d cpos n=%0h v=%0h", label, cyc, n_cpos, v_cpos); end
            if (n_rov !== v_rov) begin mis_cnt[7]=mis_cnt[7]+1; part_errs=part_errs+1;
                if (part_errs < 8) $display("  [ERR] %0s cyc=%0d rov n=%b v=%b", label, cyc, n_rov, v_rov); end
            if (n_alarm !== v_alarm) begin mis_cnt[8]=mis_cnt[8]+1; part_errs=part_errs+1;
                if (part_errs < 8) $display("  [ERR] %0s cyc=%0d alm n=%b v=%b", label, cyc, n_alarm, v_alarm); end
            if (n_why !== v_why) begin mis_cnt[9]=mis_cnt[9]+1; part_errs=part_errs+1;
                if (part_errs < 8) $display("  [ERR] %0s cyc=%0d why n=%0h v=%0h", label, cyc, n_why, v_why); end
            if (n_coll !== v_coll) begin mis_cnt[10]=mis_cnt[10]+1; part_errs=part_errs+1;
                if (part_errs < 8) $display("  [ERR] %0s cyc=%0d coll n=%b v=%b", label, cyc, n_coll, v_coll); end
            if (n_mis !== v_mis) begin mis_cnt[11]=mis_cnt[11]+1; part_errs=part_errs+1;
                if (part_errs < 8) $display("  [ERR] %0s cyc=%0d mis n=%b v=%b", label, cyc, n_mis, v_mis); end
        end
    endtask

    task cmp_ready(input string label, input integer cyc);
        begin
            #1;
            if (n_ready !== v_ready) begin mis_cnt[0]=mis_cnt[0]+1; part_errs=part_errs+1;
                if (part_errs < 8) $display("  [ERR] %0s cyc=%0d ready n=%b v=%b", label, cyc, n_ready, v_ready); end
        end
    endtask

    task drive_common(input integer s_ce, input integer s_iv, input integer s_ph,
                      input integer s_fl, input integer s_fm, input integer s_cl);
        begin
            @(negedge clk);
            ce           = s_ce[0];
            i_valid      = s_iv[0];
            i_phase      = s_ph[11:0];
            i_force_load = s_fl[0];
            i_force_mask = s_fm[12:0];
            i_clear      = s_cl[0];
        end
    endtask

    // ---- v4 .vec scenario files (17 fields; expected columns ignored) ----
    task run_scen(input string vec_path, input string label,
                  input reg en_v, input reg [7:0] dw_v);
        integer fd, rc, cyc, line_cnt, parse_errs, ok;
        integer s_ce, s_iv, s_ph, s_fl, s_fm, s_cl;
        integer x_rdy, x_ov, x_sin, x_msk, x_pos, x_cpos, x_rov, x_alm, x_why, x_col, x_mis;
        string line;
        begin
            do_reset(en_v, dw_v);
            part_errs = 0; line_cnt = 0; parse_errs = 0; cyc = 0;
            fd = $fopen(vec_path, "r");
            if (fd == 0) begin $display("[FAIL] cannot open %0s", vec_path); $finish(1); end
            while ($fgets(line, fd)) begin
                if (!is_blank(line)) begin
                    line_cnt = line_cnt + 1;
                    rc = $sscanf(line, "%d %d %h %d %h %d %d %d %h %h %h %h %d %d %h %d %d",
                                 s_ce, s_iv, s_ph, s_fl, s_fm, s_cl,
                                 x_rdy, x_ov, x_sin, x_msk, x_pos, x_cpos, x_rov, x_alm, x_why, x_col, x_mis);
                    if (rc != 17) begin
                        parse_errs = parse_errs + 1;
                    end else begin
                        drive_common(s_ce, s_iv, s_ph, s_fl, s_fm, s_cl);
                        cmp_ready(label, cyc);
                        @(posedge clk);
                        cmp_post(label, cyc);
                        cyc = cyc + 1;
                    end
                end
            end
            $fclose(fd);
            ok = (part_errs == 0) && (parse_errs == 0) && (cyc > 0) && (cyc == line_cnt);
            $display("  [%0s] EQUIV %-16s cycles=%0d lines=%0d parse_errs=%0d errs=%0d",
                     ok ? "PASS" : "FAIL", label, cyc, line_cnt, parse_errs, part_errs);
            total_errs = total_errs + part_errs;
            if (!ok && (part_errs == 0)) total_errs = total_errs + 1;
            part_errs = 0;
        end
    endtask

    // ---- random segment ----
    task run_random(input integer ncyc);
        integer cyc, r;
        reg en_r;
        begin
            do_reset(1'b1, 8'd2);
            en_r = 1'b1;
            part_errs = 0;
            $srandom(seed);
            for (cyc = 0; cyc < ncyc; cyc = cyc + 1) begin
                r = $urandom;
                @(negedge clk);
                ce      = (r % 10 != 0);
                i_valid = ((r >> 4) % 7 != 0);
                i_phase = $urandom_range(0, 4095);
                i_rsr_en = en_r;
                i_dwell  = 8'd2;
                i_clear      = ((r >> 8) % 800 == 0);
                i_force_load = ((r >> 12) % 400 == 0);
                i_force_mask = i_force_load ? mask92[$urandom % 92] : 13'd0;
                if ((r >> 16) % 211 == 0) en_r = ~en_r;
                cmp_ready("random", cyc);
                @(posedge clk);
                cmp_post("random", cyc);
            end
            $display("  [%0s] EQUIV random        cycles=%0d errs=%0d", (part_errs==0)?"PASS":"FAIL", ncyc, part_errs);
            total_errs = total_errs + part_errs;
            part_errs = 0;
        end
    endtask

    // dedicated A3n run: fault window mismatch must be > 0.
    // Clean deterministic stimulus (ce=1, valid=1, en=1, no force_load/clear)
    // so the 20-cycle Rz[3] fault propagates to the outputs unmasked.
    // Mismatches are counted in three windows: pre (< fault_cyc, must be 0),
    // win ([fault_cyc, fault_cyc+80), must be > 0), post (>= fault_cyc+80).
    task run_selftest(input integer ncyc);
        integer cyc, e0;
        reg saved_bit;
        begin
            if (ncyc <= fault_cyc + 80) begin
                $display("[FAIL] A3N ncyc=%0d <= fault_cyc+80=%0d", ncyc, fault_cyc + 80);
                $finish(1);
            end
            do_reset(1'b1, 8'd2);
            part_errs = 0; pre_errs = 0; win_errs = 0; post_errs = 0;
            i_phase = 12'd0;
            for (cyc = 0; cyc < ncyc; cyc = cyc + 1) begin
                @(negedge clk);
                ce           = 1'b1;
                i_valid      = 1'b1;
                i_phase      = i_phase + 12'd733;
                i_rsr_en     = 1'b1;
                i_dwell      = 8'd2;
                i_clear      = 1'b0;
                i_force_load = 1'b0;
                i_force_mask = 13'd0;
                if (cyc == fault_cyc) begin
                    saved_bit = dut_new.Rz[3][17];
                    force dut_new.Rz[3][17] = ~saved_bit;
                end
                if (cyc == fault_cyc + 20) release dut_new.Rz[3][17];
                e0 = part_errs;
                cmp_ready("selftest", cyc);
                @(posedge clk);
                cmp_post("selftest", cyc);
                if (cyc < fault_cyc) pre_errs = pre_errs + (part_errs - e0);
                else if (cyc < fault_cyc + 80) win_errs = win_errs + (part_errs - e0);
                else post_errs = post_errs + (part_errs - e0);
            end
            if ((pre_errs == 0) && (win_errs > 0))
                $display("  [PASS] A3N_SELF_PROOF fault_cyc=%0d pre=%0d win=%0d post=%0d",
                         fault_cyc, pre_errs, win_errs, post_errs);
            else begin
                $display("  [FAIL] A3N_SELF_PROOF fault_cyc=%0d pre=%0d win=%0d post=%0d",
                         fault_cyc, pre_errs, win_errs, post_errs);
                total_errs = total_errs + 1;
            end
            part_errs = 0;
        end
    endtask

    initial begin
        for (int k = 0; k < 12; k = k + 1) mis_cnt[k] = 0;
        vec_dir = "rsr_v4p/sim/vectors_v2";
        if (!$value$plusargs("VEC_DIR=%s", vec_dir)) vec_dir = "rsr_v4p/sim/vectors_v2";
        if (!$value$plusargs("NRAND=%d", nrand)) nrand = 20000;
        if (!$value$plusargs("SEED=%d", seed)) seed = 20261205;
        if (!$value$plusargs("FAULT_CYC=%d", fault_cyc)) fault_cyc = -1;

        $display("========================================================================");
        $display("  RSR P2 CR EQUIV vs v4 XSIM  NRAND=%0d SEED=%0d FAULT_CYC=%0d", nrand, seed, fault_cyc);
        $display("========================================================================");

        run_scen({vec_dir, "/clean_roving.vec"},  "clean_roving",  1'b1, 8'd2);
        run_scen({vec_dir, "/static_en0.vec"},    "static_en0",    1'b0, 8'd2);
        run_scen({vec_dir, "/forceload_ce.vec"},  "forceload_ce",  1'b1, 8'd2);
        scen_errs = total_errs;

        if (fault_cyc >= 0) begin
            run_selftest(nrand);
        end else begin
            run_random(nrand);
        end

        $display("EQUIV_MIS_COUNT rdy=%0d vld=%0d q0=%0d q1z=%0d msk=%0d pos=%0d cpos=%0d rov=%0d alm=%0d why=%0d col=%0d mis=%0d",
                 mis_cnt[0],mis_cnt[1],mis_cnt[2],mis_cnt[3],mis_cnt[4],mis_cnt[5],mis_cnt[6],
                 mis_cnt[7],mis_cnt[8],mis_cnt[9],mis_cnt[10],mis_cnt[11]);
        if (fault_cyc >= 0) begin
            if ((scen_errs == 0) && (pre_errs == 0) && (win_errs > 0))
                $display("TB_CR_EQUIV A3N_SELF_PROOF PASS (fault_cyc=%0d pre=%0d win=%0d post=%0d)",
                         fault_cyc, pre_errs, win_errs, post_errs);
            else begin
                $display("TB_CR_EQUIV A3N_SELF_PROOF FAIL (fault_cyc=%0d pre=%0d win=%0d post=%0d total_errs=%0d)",
                         fault_cyc, pre_errs, win_errs, post_errs, total_errs);
                $finish(1);
            end
        end else begin
            if (total_errs == 0)
                $display("TB_CR_EQUIV PASS (0 mismatches)");
            else begin
                $display("TB_CR_EQUIV FAIL total_errs=%0d", total_errs);
                $finish(1);
            end
        end
        $finish;
    end
endmodule

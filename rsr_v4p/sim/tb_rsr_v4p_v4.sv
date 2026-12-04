`timescale 1ns/1ps

module tb_rsr_v4p_v4;
    reg         clk = 1'b0;
    always #5 clk = ~clk;

    reg         rst, ce, i_valid, i_rsr_en, i_clear, i_force_load;
    reg  [11:0] i_phase;
    reg  [7:0]  i_dwell;
    reg  [12:0] i_force_mask;

    wire               o_ready, o_valid, o_rov, o_alarm, o_coll, o_mis;
    wire signed [11:0] o_sin;
    wire [12:0]        o_mask;
    wire [3:0]         o_pos, o_cpos;
    wire [1:0]         o_why;

    cordic_sin_rsr_v4p_v4 #(
        .R_MAX(2), .STOP_AT_RMAX(0), .SWEEPS(1), .NDEC(2), .DWELL_FIXED(0)
    ) dut (
        .clk(clk), .rst(rst), .ce(ce),
        .i_valid(i_valid), .i_phase(i_phase), .o_ready(o_ready),
        .o_valid(o_valid), .o_sin(o_sin),
        .i_rsr_en(i_rsr_en), .i_dwell(i_dwell), .i_clear(i_clear),
        .i_force_mask(i_force_mask), .i_force_load(i_force_load),
        .o_mask(o_mask), .o_pos(o_pos), .o_cpos(o_cpos),
        .o_roving(o_rov), .o_alarm(o_alarm), .o_alarm_why(o_why),
        .o_coll(o_coll), .o_mis(o_mis)
    );

    reg [11:0] ref10 [0:4095];
    reg [11:0] ref11 [0:4095];
    reg [11:0] ref12 [0:4095];
    reg [11:0] ref13 [0:4095];

    integer total_errs = 0;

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

    task run_vec(input string vec_path, input string label, input reg en_v, input reg [7:0] dw_v, input reg strict_mis_coll);
        integer fd, rc, cyc, errs;
        integer s_ce, s_iv, s_ph, s_fl, s_fm, s_cl;
        integer x_rdy, x_ov, x_sin, x_msk, x_pos, x_cpos, x_rov, x_alm, x_why, x_col, x_mis;
        begin
            do_reset(en_v, dw_v);
            fd = $fopen(vec_path, "r");
            if (fd == 0) begin
                $display("[FAIL] cannot open %0s", vec_path);
                $finish(1);
            end
            cyc = 0; errs = 0;
            while (!$feof(fd)) begin
                rc = $fscanf(fd, "%d %d %h %d %h %d %d %d %h %h %h %h %d %d %h %d %d\n",
                             s_ce, s_iv, s_ph, s_fl, s_fm, s_cl,
                             x_rdy, x_ov, x_sin, x_msk, x_pos, x_cpos, x_rov, x_alm, x_why, x_col, x_mis);
                if (rc == 17) begin
                    @(negedge clk);
                    ce           = s_ce[0];
                    i_valid      = s_iv[0];
                    i_phase      = s_ph[11:0];
                    i_force_load = s_fl[0];
                    i_force_mask = s_fm[12:0];
                    i_clear      = s_cl[0];
                    #1;
                    if (o_ready !== x_rdy[0]) begin
                        if (errs < 8) $display("  [ERR] %0s cyc=%0d ready got=%b exp=%b", label, cyc, o_ready, x_rdy[0]);
                        errs = errs + 1;
                    end
                    @(posedge clk);
                    #1;
                    if (o_valid !== x_ov[0] ||
                        (o_valid && o_sin !== $signed(x_sin[11:0])) ||
                        o_mask !== x_msk[12:0] ||
                        o_pos  !== x_pos[3:0] ||
                        o_cpos !== x_cpos[3:0] ||
                        o_rov  !== x_rov[0] ||
                        o_alarm !== x_alm[0] ||
                        o_why  !== x_why[1:0] ||
                        (strict_mis_coll && (o_coll !== x_col[0] || o_mis !== x_mis[0]))) begin
                        if (errs < 8) begin
                            $display("  [ERR] %0s cyc=%0d got(v=%b sin=%03h msk=%04h p=%0h c=%0h rov=%b alm=%b why=%0h col=%b mis=%b) exp(v=%b sin=%03h msk=%04h p=%0h c=%0h rov=%b alm=%b why=%0h col=%b mis=%b)",
                                     label, cyc,
                                     o_valid, o_sin, o_mask, o_pos, o_cpos, o_rov, o_alarm, o_why, o_coll, o_mis,
                                     x_ov[0], x_sin[11:0], x_msk[12:0], x_pos[3:0], x_cpos[3:0], x_rov[0], x_alm[0], x_why[1:0], x_col[0], x_mis[0]);
                        end
                        errs = errs + 1;
                    end
                    cyc = cyc + 1;
                end
            end
            $fclose(fd);
            $display("  [%0s] %-42s cycles=%0d errs=%0d", (errs == 0) ? "PASS" : "FAIL", label, cyc, errs);
            total_errs = total_errs + errs;
        end
    endtask

    reg [11:0] in_fifo [0:65535];
    integer    wr_ptr, rd_ptr;

    function [11:0] ref_lookup(input integer n_act, input [11:0] code);
        case (n_act)
            10: ref_lookup = ref10[code];
            11: ref_lookup = ref11[code];
            12: ref_lookup = ref12[code];
            default: ref_lookup = ref13[code];
        endcase
    endfunction

    function integer popc13(input [12:0] v);
        integer k, s;
        begin
            s = 0;
            for (k = 0; k < 13; k = k + 1) s = s + v[k];
            popc13 = s;
        end
    endfunction

    task clear_faults();
        begin
            release dut.g_st[9].u_st.in0_y[11];
            release dut.g_st[10].u_st.in1_y[11];
            release dut.g_st[4].u_st.in1_y[13];
            release dut.g_st[5].u_st.in2_y[13];
            release dut.g_st[12].u_st.in0_y[14];
            release dut.g_st[12].u_st.in1_x[12];
            release dut.g_st[12].u_st.a_y[10];
            release dut.g_st[6].u_st.d_z[17:12];
            release dut.g_st[11].u_st.sq_out_o[0];
            release dut.g_st[5].u_st.sa_o[0];
            release dut.mis_comb;
            release dut.g_st[4].u_st.in0_y[12];
            release dut.g_st[5].u_st.in1_y[12];
            release dut.g_st[12].u_st.in1_x[11];
            release dut.g_st[4].u_st.in1_z[15];
            release dut.g_st[5].u_st.in2_z[15];
            release dut.g_st[6].u_st.in3_z[15];
            release dut.Rz[0];
            release dut.g_st[1].u_st.d_y[12];
            release dut.g_st[3].u_st.g_in3.mx;
            release dut.g_st[4].u_st.g_in3.mz;
            release dut.g_st[2].u_st.g_in2.mx;
            release dut.g_st[1].u_st.g_in1.sel1;
            release dut.g_out[1].u_out.sin_q;
            release dut.g_out[2].u_out.valid_q;
            release dut.Rx[5][12];
            release dut.g_st[12].u_st.q_y;
        end
    endtask

    task set_fault(input [4:0] fmode);
        begin
            case (fmode)
                5'd1: begin
                    force dut.g_st[9].u_st.in0_y[11]  = 1'b1;
                    force dut.g_st[10].u_st.in1_y[11] = 1'b1;
                end
                5'd2: begin
                    force dut.g_st[4].u_st.in1_y[13] = 1'b1;
                    force dut.g_st[5].u_st.in2_y[13] = 1'b1;
                end
                5'd3: force dut.g_st[12].u_st.in0_y[14] = 1'b1;
                5'd4: force dut.g_st[12].u_st.in1_x[12] = 1'b1;
                5'd5: force dut.g_st[12].u_st.a_y[10]   = 1'b1;
                5'd6: force dut.g_st[6].u_st.d_z[17:12] = ~dut.g_st[6].u_st.a_z[17:12];
                5'd7: force dut.g_st[11].u_st.sq_out_o[0] = 1'b1;
                5'd8: force dut.g_st[5].u_st.sa_o[0]      = 1'b1;
                5'd9: force dut.mis_comb = 1'b1;
                5'd10: begin
                    force dut.g_st[4].u_st.in0_y[12] = 1'b1;
                    force dut.g_st[5].u_st.in1_y[12] = 1'b1;
                end
                5'd11: begin
                    force dut.g_st[4].u_st.in1_z[15] = 1'b1;
                    force dut.g_st[5].u_st.in2_z[15] = 1'b1;
                    force dut.g_st[6].u_st.in3_z[15] = 1'b1;
                end
                5'd12: force dut.Rz[0] = dut.z0 ^ 18'h08000;
                5'd13: force dut.g_st[1].u_st.d_y[12] = 1'b0;
                // ---- NEW v4 TARGETED SILICON-ESCAPE REGRESSION CASES ----
                // F14: v4p3_00201/00396/00759 exact branch-split: st[1].q_x[15]->st[3].in1 ONLY (0 flips x2[15]=1)
                5'd14: force dut.g_st[3].u_st.g_in3.mx =
                    (dut.g_st[3].u_st.g_in3.sel3 == 2'd1) ? (dut.g_st[3].u_st.in1_x & ~19'h08000) :
                    (dut.g_st[3].u_st.g_in3.sel3 == 2'd0) ? dut.g_st[3].u_st.in0_x :
                    (dut.g_st[3].u_st.g_in3.sel3 == 2'd2) ? dut.g_st[3].u_st.in2_x : dut.g_st[3].u_st.in3_x;
                // F15: v4p3_00230/00377 exact branch-split: st[3].q_z[17]->st[4].in0 ONLY (st[5].in1 clean!)
                5'd15: force dut.g_st[4].u_st.g_in3.mz =
                    (dut.g_st[4].u_st.g_in3.sel3 == 2'd0) ? (dut.g_st[4].u_st.in0_z | 18'h20000) :
                    (dut.g_st[4].u_st.g_in3.sel3 == 2'd1) ? dut.g_st[4].u_st.in1_z :
                    (dut.g_st[4].u_st.g_in3.sel3 == 2'd2) ? dut.g_st[4].u_st.in2_z : dut.g_st[4].u_st.in3_z;
                // F16: v4p2_00128 exact constant-bit: st[1].q_x[15]->st[2].in0 stuck-1 ONLY (x2[15]==1 invisible at pos=2, x1[15]==0 corrupts pos=0!)
                5'd16: force dut.g_st[2].u_st.g_in2.mx =
                    (dut.g_st[2].u_st.g_in2.sel2 == 2'd0) ? (dut.g_st[2].u_st.in0_x | 19'h08000) :
                    (dut.g_st[2].u_st.g_in2.sel2 == 2'd1) ? dut.g_st[2].u_st.in1_x : dut.g_st[2].u_st.in2_x;
                // F17: v4p2_01833 / v4p3_00194 replica: byp[0] LUT flips 0->1 ONLY at pos==5 && !mask[0]
                5'd17: force dut.g_st[1].u_st.g_in1.sel1 = dut.byp[0] | (!dut.mask[0] && dut.rov_eff && (dut.pos == 4'd5));
                // F18: byp[0] LUT flips 1->0 ONLY at pos==0 && !mask[0]
                5'd18: force dut.g_st[1].u_st.g_in1.sel1 = dut.byp[0] & !(!dut.mask[0] && dut.rov_eff && (dut.pos == 4'd0));
                // F19: v4p3_00072 / 00234 replica: Output TMR lane 1 sin_q corrupted
                5'd19: force dut.g_out[1].u_out.sin_q = 12'h5A5;
                // F20: Output TMR lane 2 valid_q stuck-0
                5'd20: force dut.g_out[2].u_out.valid_q = 1'b0;
                // F21: st[4] output FF q_x[12] stuck-1 (post-Pre-FF sq_q[4]!)
                5'd21: force dut.Rx[5][12] = 1'b1;
                // F22: st[12] output FF q_y stuck (covered by Post-FF sq_out[12]!)
                5'd22: force dut.g_st[12].u_st.q_y = 19'h12345;
                // F23: st[1].sel1 permanently stuck-0 -> tries st[0], rolls back, removes st[1] (mask=0002)!
                5'd23: force dut.g_st[1].u_st.g_in1.sel1 = 1'b0;
                default: ;
            endcase
        end
    endtask

    task run_fault_case(
        input string  label,
        input [4:0]   fmode,
        input [12:0]  exp_mask,
        input         exp_alarm,
        input [1:0]   exp_why,
        input         check_golden_tail,
        input integer total_cyc
    );
        integer cyc, n_act, tail_bad, tail_seen, out_cnt;
        reg [11:0] code, got_sin, exp_sin;
        reg ok, in_tail;
        begin
            clear_faults();
            do_reset(1'b1, 8'd4);
            wr_ptr = 0; rd_ptr = 0;
            out_cnt = 0; tail_bad = 0; tail_seen = 0;
            code = 12'd0;

            for (cyc = 0; cyc < total_cyc; cyc = cyc + 1) begin
                @(negedge clk);
                if (cyc == 40) set_fault(fmode);
                if (fmode == 5'd10 && cyc == 14000) force dut.g_st[12].u_st.in1_x[11] = 1'b1;
                // Drain pipeline cleanly for 32 cycles right before the Run-B tail check (matches KC705 Run A -> Run B)
                if (cyc >= total_cyc - 4264 && cyc < total_cyc - 4232) begin
                    i_valid = 1'b0;
                end else begin
                    if (cyc == total_cyc - 4232) begin
                        wr_ptr = 0;
                        rd_ptr = 0;
                    end
                    i_valid = 1'b1;
                end
                in_tail = (cyc >= total_cyc - 4232);
                i_phase = code;
                #1;
                if (i_valid && o_ready) begin
                    in_fifo[wr_ptr] = code;
                    wr_ptr = wr_ptr + 1;
                    code = (code + 12'd17) & 12'hFFF;
                end
                @(posedge clk);
                #1;
                if (o_valid && in_tail) begin
                    n_act   = 13 - popc13(o_mask) - (o_rov ? 1 : 0);
                    exp_sin = ref_lookup(n_act, in_fifo[rd_ptr]);
                    got_sin = o_sin;
                    if (got_sin !== exp_sin) tail_bad = tail_bad + 1;
                    tail_seen = tail_seen + 1;
                    rd_ptr  = rd_ptr + 1;
                    out_cnt = out_cnt + 1;
                end
            end
            clear_faults();
            n_act = 13 - popc13(o_mask) - (o_rov ? 1 : 0);
            ok = ((!check_golden_tail) || (tail_bad == 0)) && (tail_seen > 2000) &&
                 (o_mask === exp_mask) && (o_alarm === exp_alarm) &&
                 (!exp_alarm || o_why === exp_why);
            $display("  [%0s] %-50s mask=%04h rov=%b alm=%b(why=%0d) n_act=%0d tail_bad=%0d/%0d",
                     ok ? "PASS" : "FAIL", label, o_mask, o_rov, o_alarm, o_why, n_act, tail_bad, tail_seen);
            if (!ok) total_errs = total_errs + 1;
        end
    endtask

    initial begin
        $readmemh("/home/xdu/JuWade_research/cordic_error/rsr_v4p/sim/vectors_v2/ref_10.hex", ref10);
        $readmemh("/home/xdu/JuWade_research/cordic_error/rsr_v4p/sim/vectors_v2/ref_11.hex", ref11);
        $readmemh("/home/xdu/JuWade_research/cordic_error/rsr_v4p/sim/vectors_v2/ref_12.hex", ref12);
        $readmemh("/home/xdu/JuWade_research/cordic_error/rsr_v4p/sim/vectors_v2/ref_13.hex", ref13);

        $display("========================================================================");
        $display("  RSR-v4P v4 (Pre-FF sq_q + All-Link Sweep + Output TMR) XSIM Suite");
        $display("========================================================================");

        $display("=== Phase 1: Clean Vector Parity vs v2 Golden Vectors ===");
        run_vec("/home/xdu/JuWade_research/cordic_error/rsr_v4p/sim/vectors_v2/clean_roving.vec", "1. Clean roving (en=1, dwell=2)", 1'b1, 8'd2, 1'b1);
        run_vec("/home/xdu/JuWade_research/cordic_error/rsr_v4p/sim/vectors_v2/static_en0.vec",   "2. Static 13-stage (en=0)",       1'b0, 8'd2, 1'b1);
        run_vec("/home/xdu/JuWade_research/cordic_error/rsr_v4p/sim/vectors_v2/forceload_ce.vec", "3. force_load + ce + clear",      1'b1, 8'd2, 1'b0);

        $display("=== Phase 2: RTL Fault Injection (F1..F13 Legacy + F14..F22 v4 Targets) ===");
        run_fault_case("F1.  Mech-A1 R[9]->{st9.in0,st10.in1}",            5'd1,  13'h0100, 1'b0, 2'd0, 1'b1, 24000);
        run_fault_case("F2.  Mech-A2 R[3]->{st4.in1,st5.in2}",            5'd2,  13'h0030, 1'b0, 2'd0, 1'b1, 28000);
        run_fault_case("F3.  Mech-C1 st[12].in0 fault",                   5'd3,  13'h0800, 1'b0, 2'd0, 1'b1, 24000);
        run_fault_case("F4.  Mech-C2 st[12].in1 fault",                   5'd4,  13'h1000, 1'b0, 2'd0, 1'b1, 24000);
        run_fault_case("F5.  Mech-C3 st[12] post-MUX rollback",           5'd5,  13'h1000, 1'b0, 2'd0, 1'b1, 24000);
        run_fault_case("F6.  Mech-SIG0 st[6] 6-bit carry burst",          5'd6,  13'h0040, 1'b0, 2'd0, 1'b1, 24000);
        run_fault_case("F7.  Observer sq_out[11] fault",                  5'd7,  13'h0800, 1'b0, 2'd0, 1'b1, 24000);
        run_fault_case("F8.  Observer sa[5] fault",                       5'd8,  13'h0020, 1'b0, 2'd0, 1'b1, 24000);
        run_fault_case("F9.  Comparator stuck-1 -> NDEC alarm",           5'd9,  13'h0000, 1'b1, 2'd3, 1'b1, 24000);
        run_fault_case("F10. Seq 2-fault (st3 trunk + st12.in1)",         5'd10, 13'h1008, 1'b0, 2'd0, 1'b1, 42000);
        run_fault_case("F11. Mech-A3 3-way sub-trunk -> safe alarm",      5'd11, 13'h0030, 1'b1, 2'd2, 1'b1, 36000);
        run_fault_case("F12. z0_reg[15] common-mode -> safe alarm",       5'd12, 13'h0003, 1'b1, 2'd2, 1'b0, 36000);
        run_fault_case("F13. st[1] fused shifter+adder fault",            5'd13, 13'h0002, 1'b0, 2'd0, 1'b1, 24000);
        run_fault_case("F14. v3-F_alarm: st[1].q_x[15]->st[3].in1 ONLY",  5'd14, 13'h0008, 1'b0, 2'd0, 1'b1, 24000);
        run_fault_case("F15. v3-F_alarm: st[3].q_z[17]->st[4].in0 ONLY",  5'd15, 13'h0010, 1'b0, 2'd0, 1'b1, 24000);
        run_fault_case("F16. v2-F_silent: st[1].q_x[15]->st[2].in0 =1",   5'd16, 13'h0002, 1'b0, 2'd0, 1'b1, 24000);
        run_fault_case("F17. v2/v3-F_silent: byp[0] 0->1 at pos==5",      5'd17, 13'h0001, 1'b0, 2'd0, 1'b1, 24000);
        run_fault_case("F18. byp[0] 1->0 at pos==0 -> removes st[0]",     5'd18, 13'h0001, 1'b0, 2'd0, 1'b1, 24000);
        run_fault_case("F19. v3-output: TMR lane 1 sin_q corrupted",      5'd19, 13'h0000, 1'b0, 2'd0, 1'b1, 24000);
        run_fault_case("F20. v3-output: TMR lane 2 valid_q stuck-0",      5'd20, 13'h0000, 1'b0, 2'd0, 1'b1, 24000);
        run_fault_case("F21. st[4].q_x[12] FF stuck-1 (Pre-FF sq_q[4])",  5'd21, 13'h0010, 1'b0, 2'd0, 1'b1, 24000);
        run_fault_case("F22. st[12].q_y[13] FF stuck-1 (Post-FF sq[12])", 5'd22, 13'h1000, 1'b0, 2'd0, 1'b1, 24000);
        run_fault_case("F23. st[1].sel1 perm stuck-0 -> rollback st[1]",   5'd23, 13'h0002, 1'b0, 2'd0, 1'b1, 32000);

        if (total_errs == 0)
            $display("ALL RSR-v4P v4 OFFICIAL XSIM TESTS PASSED (0 ERRORS)!");
        else begin
            $display("FAILED: total_errs = %0d", total_errs);
            $finish(1);
        end
        $finish;
    end
endmodule

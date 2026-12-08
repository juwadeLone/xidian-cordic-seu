`timescale 1ns/1ps
// P2 six-mode protected-kernel testbench.  All file paths come from plusargs.
// Parts (each xsim run executes the requested parts):
//   +PART_CLEAN=1 [+SCEN=clean_roving|static_en0|forceload_ce]
//   +PART_FAULT=1   (F1..F23)
//   +PART_HEALTH=1 +HMODE=static|roving +HMASK_FILE=<file> +HNVEC=<n> +HOOR=<0|1> +HDWELL=<n>
//   +PART_STUCK=1  +STUCK_FILE=<file>   (lines: cls idx ; cls 0=R0 1=CA 2=CQ)
module tb_rsr_modes #(parameter string MODE = "CR");
    reg         clk = 1'b0;
    always #5 clk = ~clk;

    reg         rst, ce, i_valid, i_rsr_en, i_clear, i_force_load;
    reg  [11:0] i_x, i_y, i_z;
    reg  [7:0]  i_dwell;
    reg  [12:0] i_force_mask;

    wire               o_ready, o_valid, o_rov, o_alarm, o_coll, o_mis;
    wire signed [11:0] o_q0, o_q1;
    wire [12:0]        o_mask;
    wire [3:0]         o_pos, o_cpos;
    wire [1:0]         o_why;

    cordic_rsr_modes #(
        .R_MAX(2), .STOP_AT_RMAX(0), .SWEEPS(1), .NDEC(2), .DWELL_FIXED(0), .MODE({MODE[0], MODE[1]})
    ) dut (
        .clk(clk), .rst(rst), .ce(ce),
        .i_valid(i_valid), .i_z(i_z), .i_x(i_x), .i_y(i_y),
        .o_ready(o_ready), .o_valid(o_valid), .o_q0(o_q0), .o_q1(o_q1),
        .i_rsr_en(i_rsr_en), .i_dwell(i_dwell), .i_clear(i_clear),
        .i_force_mask(i_force_mask), .i_force_load(i_force_load),
        .o_mask(o_mask), .o_pos(o_pos), .o_cpos(o_cpos),
        .o_roving(o_rov), .o_alarm(o_alarm), .o_alarm_why(o_why),
        .o_coll(o_coll), .o_mis(o_mis)
    );

    integer total_errs = 0;
    string  vec_dir;
    integer part_clean = 0, part_fault = 0, part_health = 0, part_stuck = 0;
    string  scen_only = "";
    string  hmode = "static", hmask_file = "", stuck_file = "";
    integer hnvec = 4096, hoor = 0, hdwell = 4;

    // vector store (normal + optional OOR)
    reg [11:0] vx [0:65535], vy [0:65535], vz [0:65535];
    reg [11:0] ox [0:65535], oy [0:65535], oz [0:65535];
    integer    nvec = 0, noor = 0;
    reg [11:0] ref0 [0:13][0:65535];
    reg [11:0] ref1 [0:13][0:65535];
    reg [11:0] oref0 [0:13][0:65535];
    reg [11:0] oref1 [0:13][0:65535];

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

    function integer ref_nact(input integer n_act);
        ref_nact = (n_act >= 10 && n_act <= 13) ? n_act : 13;
    endfunction

    task do_reset(input reg en_v, input reg [7:0] dw_v);
        begin
            @(negedge clk);
            rst          = 1'b1;
            ce           = 1'b1;
            i_valid      = 1'b0;
            i_x          = 12'd0; i_y = 12'd0; i_z = 12'd0;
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
        integer fd, rc, cyc, errs, line_cnt, parse_errs, ok;
        integer s_ce, s_iv, s_x, s_y, s_z, s_fl, s_fm, s_cl;
        integer x_rdy, x_ov, x_q0, x_q1, x_msk, x_pos, x_cpos, x_rov, x_alm, x_why, x_col, x_mis, s_idx;
        string line;
        begin
            do_reset(en_v, dw_v);
            fd = $fopen(vec_path, "r");
            if (fd == 0) begin $display("[FAIL] cannot open %0s", vec_path); $finish(1); end
            cyc = 0; errs = 0; line_cnt = 0; parse_errs = 0;
            while ($fgets(line, fd)) begin
                if (!is_blank(line)) begin
                    line_cnt = line_cnt + 1;
                    rc = $sscanf(line, "%d %d %h %h %h %d %h %d %d %d %h %h %h %h %h %d %d %h %d %d %d",
                                 s_ce, s_iv, s_x, s_y, s_z, s_fl, s_fm, s_cl,
                                 x_rdy, x_ov, x_q0, x_q1, x_msk, x_pos, x_cpos, x_rov, x_alm, x_why, x_col, x_mis, s_idx);
                    if (rc != 21) begin
                        parse_errs = parse_errs + 1;
                    end else begin
                        @(negedge clk);
                        ce           = s_ce[0];
                        i_valid      = s_iv[0];
                        i_x          = s_x[11:0]; i_y = s_y[11:0]; i_z = s_z[11:0];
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
                            (o_valid && (o_q0 !== $signed(x_q0[11:0]) || o_q1 !== $signed(x_q1[11:0]))) ||
                            o_mask !== x_msk[12:0] ||
                            o_pos  !== x_pos[3:0] ||
                            o_cpos !== x_cpos[3:0] ||
                            o_rov  !== x_rov[0] ||
                            o_alarm !== x_alm[0] ||
                            o_why  !== x_why[1:0] ||
                            (strict_mis_coll && (o_coll !== x_col[0] || o_mis !== x_mis[0]))) begin
                            if (errs < 8) begin
                                $display("  [ERR] %0s cyc=%0d got(v=%b q0=%03h q1=%03h msk=%04h p=%0h c=%0h rov=%b alm=%b why=%0h col=%b mis=%b) exp(v=%b q0=%03h q1=%03h msk=%04h p=%0h c=%0h rov=%b alm=%b why=%0h col=%b mis=%b)",
                                         label, cyc, o_valid, o_q0, o_q1, o_mask, o_pos, o_cpos, o_rov, o_alarm, o_why, o_coll, o_mis,
                                         x_ov[0], x_q0[11:0], x_q1[11:0], x_msk[12:0], x_pos[3:0], x_cpos[3:0], x_rov[0], x_alm[0], x_why[1:0], x_col[0], x_mis[0]);
                            end
                            errs = errs + 1;
                        end
                        cyc = cyc + 1;
                    end
                end
            end
            $fclose(fd);
            ok = (errs == 0) && (parse_errs == 0) && (cyc > 0) && (cyc == line_cnt);
            $display("  [%0s] %-46s cycles=%0d lines=%0d parse_errs=%0d errs=%0d",
                     ok ? "PASS" : "FAIL", label, cyc, line_cnt, parse_errs, errs);
            total_errs = total_errs + errs;
            if (!ok && (errs == 0)) total_errs = total_errs + 1;
        end
    endtask

    function integer popc13(input [12:0] v);
        integer k, s;
        begin s = 0; for (k = 0; k < 13; k = k + 1) s = s + v[k]; popc13 = s; end
    endfunction

    function integer n_act_of(input [12:0] msk, input rov, input en_v);
        n_act_of = 13 - popc13(msk) - ((en_v & rov) ? 1 : 0);
    endfunction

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
                        if (is_oor) begin ox[i] = a[11:0]; oy[i] = b[11:0]; oz[i] = c[11:0]; end
                        else begin vx[i] = a[11:0]; vy[i] = b[11:0]; vz[i] = c[11:0]; end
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

    task load_refs(input string tag, input bit is_oor, input integer exp_cnt);
        integer fd, n, i, a, b, rc, perrs;
        string p, line;
        begin
            for (n = 10; n <= 13; n = n + 1) begin
                case (n)
                    10: p = {tag, "_refq_10.hex"};
                    11: p = {tag, "_refq_11.hex"};
                    12: p = {tag, "_refq_12.hex"};
                    default: p = {tag, "_refq_13.hex"};
                endcase
                p = {vec_dir, "/", p};
                fd = $fopen(p, "r");
                if (fd == 0) begin $display("[FAIL] cannot open %0s", p); $finish(1); end
                i = 0; perrs = 0;
                while ($fgets(line, fd)) begin
                    if (!is_blank(line)) begin
                        rc = $sscanf(line, "%h %h", a, b);
                        if (rc != 2) begin
                            perrs = perrs + 1;
                        end else if (i < 65536) begin
                            if (is_oor) begin oref0[n][i] = a[11:0]; oref1[n][i] = b[11:0]; end
                            else begin ref0[n][i] = a[11:0]; ref1[n][i] = b[11:0]; end
                            i = i + 1;
                        end else begin
                            perrs = perrs + 1;
                        end
                    end
                end
                $fclose(fd);
                if ((i != exp_cnt) || (perrs > 0)) begin
                    $display("[FAIL] load_refs %0s rows=%0d exp=%0d parse_errs=%0d", p, i, exp_cnt, perrs);
                    $finish(1);
                end
            end
        end
    endtask

    integer    in_fifo [0:65535];
    integer    wr_ptr, rd_ptr;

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
            release dut.Rz[0][12];
            release dut.Rx[0][12];
            release dut.Ry[0][12];
            release dut.Rn[0];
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
                5'd1: begin force dut.g_st[9].u_st.in0_y[11]  = 1'b1; force dut.g_st[10].u_st.in1_y[11] = 1'b1; end
                5'd2: begin force dut.g_st[4].u_st.in1_y[13] = 1'b1; force dut.g_st[5].u_st.in2_y[13] = 1'b1; end
                5'd3: force dut.g_st[12].u_st.in0_y[14] = 1'b1;
                5'd4: force dut.g_st[12].u_st.in1_x[12] = 1'b1;
                5'd5: force dut.g_st[12].u_st.a_y[10]   = 1'b1;
                5'd6: force dut.g_st[6].u_st.d_z[17:12] = ~dut.g_st[6].u_st.a_z[17:12];
                5'd7: force dut.g_st[11].u_st.sq_out_o[0] = 1'b1;
                5'd8: force dut.g_st[5].u_st.sa_o[0]      = 1'b1;
                5'd9: force dut.mis_comb = 1'b1;
                5'd10: begin force dut.g_st[4].u_st.in0_y[12] = 1'b1; force dut.g_st[5].u_st.in1_y[12] = 1'b1; end
                5'd11: begin
                    force dut.g_st[4].u_st.in1_z[15] = 1'b1;
                    force dut.g_st[5].u_st.in2_z[15] = 1'b1;
                    force dut.g_st[6].u_st.in3_z[15] = 1'b1;
                end
                5'd12: force dut.Rz[0] = dut.z0 ^ 18'h08000;
                5'd13: force dut.g_st[1].u_st.d_y[12] = 1'b0;
                5'd14: force dut.g_st[3].u_st.g_in3.mx =
                    (dut.g_st[3].u_st.g_in3.sel3 == 2'd1) ? (dut.g_st[3].u_st.in1_x & ~19'h08000) :
                    (dut.g_st[3].u_st.g_in3.sel3 == 2'd0) ? dut.g_st[3].u_st.in0_x :
                    (dut.g_st[3].u_st.g_in3.sel3 == 2'd2) ? dut.g_st[3].u_st.in2_x : dut.g_st[3].u_st.in3_x;
                5'd15: force dut.g_st[4].u_st.g_in3.mz =
                    (dut.g_st[4].u_st.g_in3.sel3 == 2'd0) ? (dut.g_st[4].u_st.in0_z | 18'h20000) :
                    (dut.g_st[4].u_st.g_in3.sel3 == 2'd1) ? dut.g_st[4].u_st.in1_z :
                    (dut.g_st[4].u_st.g_in3.sel3 == 2'd2) ? dut.g_st[4].u_st.in2_z : dut.g_st[4].u_st.in3_z;
                5'd16: force dut.g_st[2].u_st.g_in2.mx =
                    (dut.g_st[2].u_st.g_in2.sel2 == 2'd0) ? (dut.g_st[2].u_st.in0_x | 19'h08000) :
                    (dut.g_st[2].u_st.g_in2.sel2 == 2'd1) ? dut.g_st[2].u_st.in1_x : dut.g_st[2].u_st.in2_x;
                5'd17: force dut.g_st[1].u_st.g_in1.sel1 = dut.byp[0] | (!dut.mask[0] && dut.rov_eff && (dut.pos == 4'd5));
                5'd18: force dut.g_st[1].u_st.g_in1.sel1 = dut.byp[0] & !(!dut.mask[0] && dut.rov_eff && (dut.pos == 4'd0));
                5'd19: force dut.g_out[1].u_out.sin_q = 12'h5A5;
                5'd20: force dut.g_out[2].u_out.valid_q = 1'b0;
                5'd21: force dut.Rx[5][12] = 1'b1;
                5'd22: force dut.g_st[12].u_st.q_y = 19'h12345;
                5'd23: force dut.g_st[1].u_st.g_in1.sel1 = 1'b0;
                default: ;
            endcase
        end
    endtask

    task run_fault_case(input string label, input [4:0] fmode, input [12:0] exp_mask,
                        input exp_alarm, input [1:0] exp_why, input check_golden_tail, input integer total_cyc);
        integer cyc, n_act, tail_bad, tail_seen, tail_bad0, tail_bad1, out_cnt, in_idx;
        reg [11:0] e0, e1;
        reg ok, in_tail;
        string outcome;
        begin
            clear_faults();
            do_reset(1'b1, 8'd4);
            wr_ptr = 0; rd_ptr = 0; out_cnt = 0; tail_bad = 0; tail_seen = 0; tail_bad0 = 0; tail_bad1 = 0;
            in_idx = 0;
            for (cyc = 0; cyc < total_cyc; cyc = cyc + 1) begin
                @(negedge clk);
                if (cyc == 40) set_fault(fmode);
                if (fmode == 5'd10 && cyc == 14000) force dut.g_st[12].u_st.in1_x[11] = 1'b1;
                if (cyc >= total_cyc - 4264 && cyc < total_cyc - 4232) begin
                    i_valid = 1'b0;
                end else begin
                    if (cyc == total_cyc - 4232) begin wr_ptr = 0; rd_ptr = 0; end
                    i_valid = 1'b1;
                end
                in_tail = (cyc >= total_cyc - 4232);
                i_x = vx[in_idx]; i_y = vy[in_idx]; i_z = vz[in_idx];
                #1;
                if (i_valid && o_ready) begin
                    in_fifo[wr_ptr] = in_idx;
                    wr_ptr = wr_ptr + 1;
                    in_idx = (in_idx + 17) % nvec;
                end
                @(posedge clk);
                #1;
                if (o_valid && in_tail) begin
                    n_act = n_act_of(o_mask, o_rov, 1'b1);
                    e0 = ref0[ref_nact(n_act)][in_fifo[rd_ptr]];
                    e1 = ref1[ref_nact(n_act)][in_fifo[rd_ptr]];
                    if (o_q0 !== $signed(e0)) tail_bad0 = tail_bad0 + 1;
                    if (o_q1 !== $signed(e1)) tail_bad1 = tail_bad1 + 1;
                    if ((o_q0 !== $signed(e0)) || (o_q1 !== $signed(e1))) tail_bad = tail_bad + 1;
                    tail_seen = tail_seen + 1;
                    rd_ptr  = rd_ptr + 1;
                    out_cnt = out_cnt + 1;
                end
            end
            clear_faults();
            n_act = n_act_of(o_mask, o_rov, 1'b1);
            ok = ((!check_golden_tail) || (tail_bad == 0)) && (tail_seen > 2000) &&
                 (o_mask === exp_mask) && (o_alarm === exp_alarm) &&
                 (!exp_alarm || o_why === exp_why);
            if (o_alarm) outcome = "alarm";
            else if (tail_bad > 0) outcome = "WRONG";
            else if (o_mask == 13'd0) outcome = "clean";
            else if (o_mask == exp_mask) outcome = "repaired";
            else outcome = "removed_other";
            $display("  [%0s] mode=%0s %-52s cycles=%0d mask=%04h rov=%b alm=%b(why=%0d) n_act=%0d tail_bad=%0d/%0d q0bad=%0d q1bad=%0d outcome=%0s%0s",
                     ok ? "PASS" : "FAIL", MODE, label, total_cyc, o_mask, o_rov, o_alarm, o_why, n_act,
                     tail_bad, tail_seen, tail_bad0, tail_bad1, outcome,
                     (outcome == "WRONG") ? " [EXCEPTION]" : "");
            if (!ok) total_errs = total_errs + 1;
        end
    endtask

    // ---- Health compare (static / roving, mask file, optional OOR) ----
    task health_pop(input integer use_oor_v, input integer en_v_v, input integer wr_v,
                    inout integer errs, inout integer seen, inout integer rd, inout integer extra_out);
        integer n_act, e0, e1;
        begin
            if (o_valid) begin
                if (rd < wr_v) begin
                    n_act = n_act_of(o_mask, o_rov, en_v_v);
                    if (use_oor_v) begin
                        e0 = oref0[ref_nact(n_act)][in_fifo[rd]];
                        e1 = oref1[ref_nact(n_act)][in_fifo[rd]];
                    end else begin
                        e0 = ref0[ref_nact(n_act)][in_fifo[rd]];
                        e1 = ref1[ref_nact(n_act)][in_fifo[rd]];
                    end
                    if ((o_q0 !== $signed(e0[11:0])) || (o_q1 !== $signed(e1[11:0]))) errs = errs + 1;
                    seen = seen + 1; rd = rd + 1;
                end else begin
                    extra_out = extra_out + 1;
                end
            end
        end
    endtask

    task run_health_mask(input [12:0] mask_v, input integer en_v, input integer dw_v,
                         input integer use_oor, input integer lim, input integer file_nvec);
        integer cyc, errs, alarm_err, mask_err, mis_err;
        integer idx, wr, rd, seen, k;
        integer extra_out, drain_err, ok;
        integer work_ph [0:3], mis_ph [0:3], work0, mis0, work_link, mis_link, work_lr0, mis_lr0;
        begin
            do_reset(en_v, dw_v);
            // one force_load cycle, then wait for ready
            @(negedge clk);
            ce = 1'b1; i_valid = 1'b0; i_force_load = 1'b1; i_force_mask = mask_v; i_clear = 1'b0;
            @(posedge clk); #1;
            @(negedge clk); i_force_load = 1'b0; i_force_mask = 13'd0;
            while (!o_ready) begin @(posedge clk); #1; end
            wr = 0; rd = 0; errs = 0; alarm_err = 0; mask_err = 0; mis_err = 0; seen = 0;
            extra_out = 0; drain_err = 0;
            for (k = 0; k < 4; k = k + 1) begin work_ph[k]=0; mis_ph[k]=0; end
            work0=0; mis0=0; work_link=0; mis_link=0; work_lr0=0; mis_lr0=0;
            idx = 0;
            for (cyc = 0; cyc < lim * 4 + 256; cyc = cyc + 1) begin
                if (idx >= lim) break;
                @(negedge clk);
                ce = 1'b1; i_valid = (idx < lim) ? 1'b1 : 1'b0;
                if (use_oor) begin i_x = ox[idx]; i_y = oy[idx]; i_z = oz[idx]; end
                else begin i_x = vx[idx]; i_y = vy[idx]; i_z = vz[idx]; end
                i_clear = 1'b0; i_force_load = 1'b0;
                #1;
                if (dut.active_cmp) begin
                    work_ph[dut.cmp_ph] = work_ph[dut.cmp_ph] + 1;
                    if (dut.mis_comb) mis_ph[dut.cmp_ph] = mis_ph[dut.cmp_ph] + 1;
                    if (((dut.cmp_ph == 2'd1) || (dut.cmp_ph == 2'd2)) && dut.use_r0) begin
                        work0 = work0 + 1; if (dut.mis_comb) mis0 = mis0 + 1;
                    end
                    if ((dut.cmp_ph == 2'd3) && dut.bg_en) begin
                        work_link = work_link + 1; if (dut.mis_comb) mis_link = mis_link + 1;
                    end
                    if ((dut.cmp_ph == 2'd3) && dut.use_r0) begin
                        work_lr0 = work_lr0 + 1; if (dut.mis_comb) mis_lr0 = mis_lr0 + 1;
                    end
                end
                if (i_valid && o_ready && idx < lim) begin
                    in_fifo[wr] = idx; wr = wr + 1; idx = idx + 1;
                end
                @(posedge clk); #1;
                health_pop(use_oor, en_v, wr, errs, seen, rd, extra_out);
                if (o_alarm) alarm_err = alarm_err + 1;
                if (o_mask !== mask_v) mask_err = mask_err + 1;
                if (en_v && (o_mis || dut.mis_comb)) mis_err = mis_err + 1;
            end
            // drain remaining outputs with i_valid = 0, then 16 watch cycles
            for (cyc = 0; cyc < 256 && rd < wr; cyc = cyc + 1) begin
                @(negedge clk);
                ce = 1'b1; i_valid = 1'b0; i_clear = 1'b0; i_force_load = 1'b0;
                @(posedge clk); #1;
                health_pop(use_oor, en_v, wr, errs, seen, rd, extra_out);
                if (o_alarm) alarm_err = alarm_err + 1;
                if (o_mask !== mask_v) mask_err = mask_err + 1;
                if (en_v && (o_mis || dut.mis_comb)) mis_err = mis_err + 1;
            end
            for (cyc = 0; cyc < 16; cyc = cyc + 1) begin
                @(negedge clk);
                ce = 1'b1; i_valid = 1'b0; i_clear = 1'b0; i_force_load = 1'b0;
                @(posedge clk); #1;
                health_pop(use_oor, en_v, wr, errs, seen, rd, extra_out);
                if (o_alarm) alarm_err = alarm_err + 1;
                if (o_mask !== mask_v) mask_err = mask_err + 1;
                if (en_v && (o_mis || dut.mis_comb)) mis_err = mis_err + 1;
            end
            if (rd < wr) drain_err = 1;
            ok = (lim > 0) && (wr == lim) && (seen == lim) && (extra_out == 0) && (drain_err == 0) &&
                 (errs == 0) && (alarm_err == 0) && (mask_err == 0) && ((!en_v) || (mis_err == 0)) &&
                 ((!en_v) || (work_ph[0]>0 && work_ph[1]>0 && work_ph[2]>0 && work_ph[3]>0 && work0>0 && work_link>0));
            $display("  [%0s] HEALTH mode=%0s tag=%0s mask=%04h en=%0d fvec=%0d lim=%0d wr=%0d seen=%0d extra=%0d drain_err=%0d errs=%0d alarm=%0d maskbad=%0d mis=%0d | cmp ph=%0d/%0d/%0d/%0d mis=%0d/%0d/%0d/%0d chk0=%0d/%0d link=%0d/%0d linkR0=%0d/%0d",
                     ok ? "PASS" : "FAIL",
                     MODE, use_oor?"OOR":"IN", mask_v, en_v, file_nvec, lim, wr, seen, extra_out, drain_err,
                     errs, alarm_err, mask_err, mis_err,
                     work_ph[0],work_ph[1],work_ph[2],work_ph[3], mis_ph[0],mis_ph[1],mis_ph[2],mis_ph[3],
                     work0,mis0, work_link,mis_link, work_lr0,mis_lr0);
            if (!ok) total_errs = total_errs + 1;
        end
    endtask

    task run_health_file();
        integer fd, m, lim, total, rc, perrs;
        reg [12:0] mv;
        string p, line;
        begin
            fd = $fopen(hmask_file, "r");
            if (fd == 0) begin $display("[FAIL] cannot open %0s", hmask_file); $finish(1); end
            total = 0; perrs = 0;
            while ($fgets(line, fd)) begin
                if (!is_blank(line)) begin
                    rc = $sscanf(line, "%h", m);
                    if (rc != 1) begin
                        perrs = perrs + 1;
                    end else begin
                        mv = m[12:0];
                        lim = (hnvec == 0) ? nvec : ((hnvec < nvec) ? hnvec : nvec);
                        run_health_mask(mv, (hmode == "roving") ? 1'b1 : 1'b0, hdwell, 0, lim, nvec);
                        total = total + 1;
                        if (hoor && (MODE == "CV" || MODE == "LV" || MODE == "HV")) begin
                            lim = (hnvec == 0) ? noor : ((hnvec < noor) ? hnvec : noor);
                            run_health_mask(mv, (hmode == "roving") ? 1'b1 : 1'b0, hdwell, 1, lim, noor);
                        end
                    end
                end
            end
            $fclose(fd);
            if ((total == 0) || (perrs > 0)) begin
                $display("[FAIL] run_health_file %0s entries=%0d parse_errs=%0d", hmask_file, total, perrs);
                $finish(1);
            end
            $display("  [DONE] HEALTH mode=%0s hmode=%0s masks=%0d", MODE, hmode, total);
        end
    endtask

    `include "inj_cases.svh"

    task run_stuck_case(input integer cls, input integer idx, input integer fstage);
        integer cyc, tail_bad, tail_bad0, tail_bad1, tail_n, n_act_end;
        integer in_idx, wr, rd, out_cnt, j, all_faulty;
        integer out_i [0:29999];
        reg [11:0] out_q0 [0:29999];
        reg [11:0] out_q1 [0:29999];
        reg [11:0] e0, e1;
        string outcome, tgt;
        integer sval;
        begin
            clear_faults(); inj_release(cls, idx);
            inj_target_info(cls, idx, tgt, sval);
            do_reset(1'b1, 8'd4);
            inj_force(cls, idx);
            wr = 0; rd = 0; out_cnt = 0; in_idx = 0;
            for (cyc = 0; cyc < 24000; cyc = cyc + 1) begin
                @(negedge clk);
                ce = 1'b1; i_valid = 1'b1; i_clear = 1'b0; i_force_load = 1'b0;
                i_x = vx[in_idx]; i_y = vy[in_idx]; i_z = vz[in_idx];
                #1;
                if (o_ready) begin in_fifo[wr] = in_idx; wr = wr + 1; in_idx = (in_idx + 17) % nvec; end
                @(posedge clk); #1;
                if (o_valid) begin
                    out_i[out_cnt]  = in_fifo[rd];
                    out_q0[out_cnt] = o_q0;
                    out_q1[out_cnt] = o_q1;
                    out_cnt = out_cnt + 1;
                    rd = rd + 1;
                end
            end
            inj_release(cls, idx);
            n_act_end = n_act_of(o_mask, o_rov, 1'b1);
            // tail = last min(4096, outputs) outputs vs REF[n_act_end] (inject_table.run_case)
            tail_n = (out_cnt < 4096) ? out_cnt : 4096;
            tail_bad = 0; tail_bad0 = 0; tail_bad1 = 0;
            for (j = 0; j < tail_n; j = j + 1) begin
                e0 = ref0[ref_nact(n_act_end)][out_i[out_cnt - tail_n + j]];
                e1 = ref1[ref_nact(n_act_end)][out_i[out_cnt - tail_n + j]];
                if (out_q0[out_cnt - tail_n + j] !== $signed(e0)) tail_bad0 = tail_bad0 + 1;
                if (out_q1[out_cnt - tail_n + j] !== $signed(e1)) tail_bad1 = tail_bad1 + 1;
                if ((out_q0[out_cnt - tail_n + j] !== $signed(e0)) ||
                    (out_q1[out_cnt - tail_n + j] !== $signed(e1))) tail_bad = tail_bad + 1;
            end
            if (o_alarm) outcome = "alarm";
            else if (tail_bad > 0) outcome = "WRONG";
            else if (o_mask == 13'd0) outcome = "clean";
            else begin
                all_faulty = (fstage >= 0);
                for (j = 0; j < 13; j = j + 1)
                    if (o_mask[j] && (j != fstage)) all_faulty = 0;
                outcome = all_faulty ? "repaired" : "removed_other";
            end
            $display("  [ROW] STUCK mode=%0s cls=%0d idx=%0d fstage=%0d target=%0s val=%0d mask=%04h rov=%b alm=%b why=%0d n_act=%0d tail_bad=%0d/%0d q0bad=%0d q1bad=%0d nout=%0d outcome=%0s",
                     MODE, cls, idx, fstage, tgt, sval, o_mask, o_rov, o_alarm, o_why, n_act_end,
                     tail_bad, tail_n, tail_bad0, tail_bad1, out_cnt, outcome);
        end
    endtask

    task run_stuck_file();
        integer fd, cls, idx, fstage, rc, perrs, entries;
        string p, line;
        begin
            fd = $fopen(stuck_file, "r");
            if (fd == 0) begin $display("[FAIL] cannot open %0s", stuck_file); $finish(1); end
            entries = 0; perrs = 0;
            while ($fgets(line, fd)) begin
                if (!is_blank(line)) begin
                    rc = $sscanf(line, "%d %d %d", cls, idx, fstage);
                    if (rc != 3) begin
                        perrs = perrs + 1;
                    end else begin
                        run_stuck_case(cls, idx, fstage);
                        entries = entries + 1;
                    end
                end
            end
            $fclose(fd);
            if ((entries == 0) || (perrs > 0)) begin
                $display("[FAIL] run_stuck_file %0s entries=%0d parse_errs=%0d", stuck_file, entries, perrs);
                $finish(1);
            end
            $display("  [DONE] STUCK mode=%0s file=%0s", MODE, stuck_file);
        end
    endtask

    task run_fault_suite();
        $display("=== F1..F23 fault regression (mode=%0s) ===", MODE);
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
        run_fault_case("F23. st[1].sel1 perm stuck-0 -> rollback st[1]",  5'd23, 13'h0002, 1'b0, 2'd0, 1'b1, 32000);
    endtask

    initial begin
        vec_dir = "rsr_modes/sim/vectors_modes";
        if (!$value$plusargs("VEC_DIR=%s", vec_dir)) vec_dir = "rsr_modes/sim/vectors_modes";
        part_clean  = 0; part_fault = 0; part_health = 0; part_stuck = 0;
        if (!$value$plusargs("PART_CLEAN=%d", part_clean)) part_clean = 0;
        if (!$value$plusargs("PART_FAULT=%d", part_fault)) part_fault = 0;
        if (!$value$plusargs("PART_HEALTH=%d", part_health)) part_health = 0;
        if (!$value$plusargs("PART_STUCK=%d", part_stuck)) part_stuck = 0;
        if (!$value$plusargs("SCEN=%s", scen_only)) scen_only = "";
        if (!$value$plusargs("HMODE=%s", hmode)) hmode = "static";
        if (!$value$plusargs("HMASK_FILE=%s", hmask_file)) hmask_file = "";
        if (!$value$plusargs("STUCK_FILE=%s", stuck_file)) stuck_file = "";
        if (!$value$plusargs("HNVEC=%d", hnvec)) hnvec = 4096;
        if (!$value$plusargs("HOOR=%d", hoor)) hoor = 0;
        if (!$value$plusargs("HDWELL=%d", hdwell)) hdwell = 4;

        $display("========================================================================");
        $display("  RSR six-mode P2 protected kernel XSIM  MODE=%0s", MODE);
        $display("========================================================================");

        if (part_clean) begin
            $display("=== Clean vector parity vs model trajectory ===");
            if (scen_only == "clean_roving" || scen_only == "")
                run_vec({vec_dir, "/", MODE, "_clean_roving.vec"}, "clean_roving", 1'b1, 8'd2, 1'b1);
            if (scen_only == "static_en0" || scen_only == "")
                run_vec({vec_dir, "/", MODE, "_static_en0.vec"},   "static_en0",   1'b0, 8'd2, 1'b1);
            if (scen_only == "forceload_ce" || scen_only == "")
                run_vec({vec_dir, "/", MODE, "_forceload_ce.vec"}, "forceload_ce", 1'b1, 8'd2, 1'b0);
        end

        if (part_fault || part_health || part_stuck) begin
            load_vectors({vec_dir, "/", MODE, "_in.txt"}, 0, nvec);
            load_refs(MODE, 0, nvec);
            if (hoor && (MODE == "CV" || MODE == "LV" || MODE == "HV")) begin
                load_vectors({vec_dir, "/", MODE, "OOR_in.txt"}, 1, noor);
                load_refs({MODE, "OOR"}, 1, noor);
            end
        end

        if (part_fault) run_fault_suite();
        if (part_health) run_health_file();
        if (part_stuck) run_stuck_file();

        if (total_errs == 0)
            $display("TB_RSR_MODES MODE=%0s PASS (0 errors)", MODE);
        else begin
            $display("TB_RSR_MODES MODE=%0s FAIL total_errs=%0d", MODE, total_errs);
            $finish(1);
        end
        $finish;
    end
endmodule

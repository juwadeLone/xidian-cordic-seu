`timescale 1ns/1ps
// Stage-3 xsim verification of the modes_board harness (task 20261206 modes_board).
// Three subsystems share the same cseu_run_modes controller with the three HV DUTs:
//   U : cordic_unprot_modes      (USE_READY=0, stim lat14, REF[12] / REF[13])
//   T : cordic_tmr_modes_diag    (USE_READY=0, TRIM=1, stim lat14, REF[12], TMR-D obs)
//   R : cordic_rsr_modes         (USE_READY=1, stim lat15, REF[12] / REF[13], RSR ctrl)
// Checks (all must PASS):
//   1 Unp-HV  full 30,178 slots m=1  -> 29,008 out, bit-exact vs REF[12], stamp unwrap
//   2 Unp-HV  4,096 slots    m=3  -> all valid out vs REF[12], stamp unwrap
//   3 TMR-D   healthy full lat14 m=1 -> 29,008 vs REF[12], obs_flags==0, obs_dis==0,
//                                        obs_obs==s_n_in
//   4 TMR-D   fault gen_dom[0].gen_st[4].u_st.q_x[10]=1, 2,000 slots -> 0 mismatches,
//             obs_flags[5]==1, obs_dis>0, obs_obs==s_n_in; release
//   5 RSR-HV  rsr_en=0 full lat15 m=1 -> 29,016 vs REF[13], o_mask==0, o_alarm==0
//   6 RSR-HV  rsr_en=1 dwell=16 full lat15 m=1 -> 29,016 vs REF[12], o_mask==0,
//             o_alarm==0, s_n_in==s_n_out==N_VALID_15
//   7 RSR-HV  fault g_st[5].u_st.q_x[10]=1: Run A + Run B (no i_clear) ->
//             o_mask==13'h0020, o_alarm==0, last 8,192 outputs of Run B vs REF[12];
//             release
module tb_modes_harness;
    // ---- per-mode parameters (all supplied via xelab -generic by run_xsim_modes.sh) ----
    parameter [15:0] MODE        = "CR";
    parameter integer ROM_AW     = 15;
    parameter integer ROM_DEPTH  = 32768;
    parameter integer NREF       = 4096;      // valid-domain vector count
    parameter integer N_SLOTS_14 = 30178;     // lat14 stimulus image slots
    parameter integer N_VALID_14 = 29008;     // lat14 valid (expected outputs)
    parameter integer N_SLOTS_15 = 30186;     // lat15 stimulus image slots
    parameter integer N_VALID_15 = 29016;     // lat15 valid (expected outputs)
    parameter integer DUAL_OUT   = 0;         // 1 for CV/HR/HV (informational)
    // ---- file paths (stimulus/reference images for this mode) ----
    parameter VEC_FILE   = "vec_rom.hex";
    parameter STIM14     = "stim_lat14.hex";
    parameter STIM15     = "stim_lat15.hex";
    parameter REF10_BIN  = "ref_10.bin";
    parameter REF11_BIN  = "ref_11.bin";
    parameter REF12_BIN  = "ref_12.bin";
    parameter REF13_BIN  = "ref_13.bin";

    reg clk = 1'b0;
    always #5 clk = ~clk;                    // 100 MHz
    reg rst = 1'b1;

    integer errors = 0;
    task automatic chk(input bit cond, input string name);
        if (cond) $display("[CHECK] %s : PASS", name);
        else begin $display("[CHECK] %s : FAIL", name); errors = errors + 1; end
    endtask

    // ================= reference tables (packed (q1<<12)|q0, 24 b used) =================
    // REF[k] is the reference for n_act = k active stages (P2 convention:
    // n_act = 13 - popcount(mask) - (en & roving)); .bin words are little-endian
    // uint32 and $fread fills the vector MSB-first, so byteswap after each read.
    reg [31:0] ref10 [0:NREF-1];
    reg [31:0] ref11 [0:NREF-1];
    reg [31:0] ref12 [0:NREF-1];
    reg [31:0] ref13 [0:NREF-1];
    localparam [15:0] BUBBLE_SENTINEL = 16'hFFFF;
    integer fi, fj;
    initial begin
        fi = $fopen(REF10_BIN, "rb");
        if (fi == 0) begin $display("FATAL: cannot open %s", REF10_BIN); $finish; end
        for (fj = 0; fj < NREF; fj = fj + 1) begin
            $fread(ref10[fj], fi);
            ref10[fj] = {ref10[fj][7:0], ref10[fj][15:8], ref10[fj][23:16], ref10[fj][31:24]};
        end
        $fclose(fi);
        fi = $fopen(REF11_BIN, "rb");
        if (fi == 0) begin $display("FATAL: cannot open %s", REF11_BIN); $finish; end
        for (fj = 0; fj < NREF; fj = fj + 1) begin
            $fread(ref11[fj], fi);
            ref11[fj] = {ref11[fj][7:0], ref11[fj][15:8], ref11[fj][23:16], ref11[fj][31:24]};
        end
        $fclose(fi);
        fi = $fopen(REF12_BIN, "rb");
        if (fi == 0) begin $display("FATAL: cannot open %s", REF12_BIN); $finish; end
        for (fj = 0; fj < NREF; fj = fj + 1) begin
            $fread(ref12[fj], fi);
            ref12[fj] = {ref12[fj][7:0], ref12[fj][15:8], ref12[fj][23:16], ref12[fj][31:24]};
        end
        $fclose(fi);
        fi = $fopen(REF13_BIN, "rb");
        if (fi == 0) begin $display("FATAL: cannot open %s", REF13_BIN); $finish; end
        for (fj = 0; fj < NREF; fj = fj + 1) begin
            $fread(ref13[fj], fi);
            ref13[fj] = {ref13[fj][7:0], ref13[fj][15:8], ref13[fj][23:16], ref13[fj][31:24]};
        end
        $fclose(fi);
        $display("[TB] reference tables loaded: %0d vectors x4", NREF);
    end

    // ================= stimulus images =================
    reg [15:0] stim_mem_u [0:65535];
    reg [15:0] stim_mem_t [0:65535];
    reg [15:0] stim_mem_r [0:65535];
    initial begin
        $readmemh(STIM14, stim_mem_u);
        $readmemh(STIM14, stim_mem_t);
        $readmemh(STIM15, stim_mem_r);
        $display("[TB] stimulus images loaded");
    end

    // ================= per-subsystem run state =================
    // expected-output queue: vec_idx of each valid slot of the current run
    reg [15:0] exp_vec_u [0:65535];
    reg [15:0] exp_vec_t [0:65535];
    reg [15:0] exp_vec_r [0:65535];
    integer    exp_n_u, exp_n_t, exp_n_r;
    // captured outputs (cap_* indexed by global capture counter; exp index =
    // capture counter - run_base_*)
    reg [31:0] cap_u [0:131071];  reg [15:0] cap_uid [0:131071]; integer nout_u, base_u;
    reg [31:0] cap_t [0:131071];  reg [15:0] cap_tid [0:131071]; integer nout_t, base_t;
    reg [31:0] cap_r [0:131071];  reg [15:0] cap_rid [0:131071]; integer nout_r, base_r;
    reg [12:0] cap_rmask [0:131071];               // o_mask sampled at each RSR output
    reg        cap_rrov  [0:131071];               // o_roving sampled at each RSR output
    integer    mism_u, mism_t, mism_r;
    integer    stampbad_u, stampbad_t, stampbad_r;
    integer    ce_u, ce_t, ce_r;                // mirrors of run ce_count (stamp check)
    reg        cmp_en_u, cmp_en_t, cmp_en_r;    // live compare enable
    reg [3:0]  cmp_ref_u, cmp_ref_t, cmp_ref_r; // 0=off 12=REF12 13=REF13

    // ---- run-controller ports ----
    reg         start_u, start_t, start_r;
    reg  [15:0] start_addr_u, start_addr_t, start_addr_r;
    reg  [15:0] count_u, count_t, count_r;
    reg  [15:0] out_base_u, out_base_t, out_base_r;
    reg  [7:0]  m_u, m_t, m_r;
    reg  [15:0] drain_u, drain_t, drain_r;
    wire        busy_u, busy_t, busy_r, done_u, done_t, done_r;
    wire [15:0] stim_addr_u, stim_addr_t, stim_addr_r;
    reg  [15:0] stim_dout_u, stim_dout_t, stim_dout_r;
    wire        out_we_u, out_we_t, out_we_r;
    wire [15:0] out_addr_u, out_addr_t, out_addr_r;
    wire [31:0] out_din_u, out_din_t, out_din_r;
    wire        dut_ce_u, dut_valid_u, dut_o_ready_u, dut_o_valid_u;
    wire [11:0] dut_x_u, dut_y_u, dut_z_u, dut_o_q0_u, dut_o_q1_u;
    wire        dut_ce_t, dut_valid_t, dut_o_ready_t, dut_o_valid_t;
    wire [11:0] dut_x_t, dut_y_t, dut_z_t, dut_o_q0_t, dut_o_q1_t;
    wire        dut_ce_r, dut_valid_r, dut_o_ready_r, dut_o_valid_r;
    wire [11:0] dut_x_r, dut_y_r, dut_z_r, dut_o_q0_r, dut_o_q1_r;
    wire        obs_clr_t;  wire [13:0] obs_flags_t;  wire [31:0] obs_dis_t, obs_obs_t;
    reg         rsr_en_r, rsr_clear_r, rsr_fload_r;
    reg [7:0]   rsr_dwell_r;
    reg [12:0]  rsr_fmask_r;

    // ---- stimulus read registers (same pattern as the harnesses) ----
    always @(posedge clk) stim_dout_u <= stim_mem_u[stim_addr_u];
    always @(posedge clk) stim_dout_t <= stim_mem_t[stim_addr_t];
    always @(posedge clk) stim_dout_r <= stim_mem_r[stim_addr_r];

    // ---- ce counters for lossless stamp[7:0] unwrap check ----
    // dut_ce is high during each ce cycle; nce mirrors ce_count (outputs are
    // stamped with ce_count+1, so at the out_we cycle nce already equals it).
    always @(posedge clk) if (dut_ce_u) ce_u <= ce_u + 1;
    always @(posedge clk) if (dut_ce_t) ce_t <= ce_t + 1;
    always @(posedge clk) if (dut_ce_r) ce_r <= ce_r + 1;

    // ---- output capture + live reference compare + stamp check ----
    function automatic bit ref_match(input [3:0] sel, input [15:0] v, input [23:0] o);
        if (sel == 4'd12) ref_match = (o === ref12[v][23:0]);
        else if (sel == 4'd13) ref_match = (o === ref13[v][23:0]);
        else ref_match = 1'b1;
    endfunction

    // P2 convention (tb_rsr_modes.sv): the reference for an output is selected by
    // the number of active stages at that output:
    //   n_act = 13 - popcount(o_mask) - ((rsr_en & o_roving) ? 1 : 0)
    function automatic integer popc13(input [12:0] v);
        integer i; popc13 = 0;
        for (i = 0; i < 13; i = i + 1) popc13 = popc13 + v[i];
    endfunction
    function automatic integer n_act_of(input [12:0] msk, input rov, input en_v);
        n_act_of = 13 - popc13(msk) - ((en_v & rov) ? 1 : 0);
    endfunction
    function automatic [23:0] ref_nact_word(input integer n_act, input [15:0] v);
        case (n_act)
            10:     ref_nact_word = ref10[v][23:0];
            11:     ref_nact_word = ref11[v][23:0];
            12:     ref_nact_word = ref12[v][23:0];
            default: ref_nact_word = ref13[v][23:0];
        endcase
    endfunction

    always @(posedge clk) begin
        if (out_we_u || out_we_t || out_we_r) begin
            if (out_we_u) begin
                if (nout_u < 131071) begin
                    cap_u[nout_u]   <= out_din_u;
                    cap_uid[nout_u] <= exp_vec_u[nout_u - base_u];
                end
                nout_u <= nout_u + 1;
                if (cmp_en_u && (nout_u - base_u) < exp_n_u &&
                    !ref_match(cmp_ref_u, exp_vec_u[nout_u - base_u], out_din_u[23:0]))
                    mism_u <= mism_u + 1;
                if (out_din_u[31:24] !== ce_u[7:0]) stampbad_u <= stampbad_u + 1;
            end
            if (out_we_t) begin
                if (nout_t < 131071) begin
                    cap_t[nout_t]   <= out_din_t;
                    cap_tid[nout_t] <= exp_vec_t[nout_t - base_t];
                end
                nout_t <= nout_t + 1;
                if (cmp_en_t && (nout_t - base_t) < exp_n_t &&
                    !ref_match(cmp_ref_t, exp_vec_t[nout_t - base_t], out_din_t[23:0]))
                    mism_t <= mism_t + 1;
                if (out_din_t[31:24] !== ce_t[7:0]) stampbad_t <= stampbad_t + 1;
            end
            if (out_we_r) begin
                if (nout_r < 131071) begin
                    cap_r[nout_r]   <= out_din_r;
                    cap_rid[nout_r] <= exp_vec_r[nout_r - base_r];
                    cap_rmask[nout_r] <= u_rsr.o_mask;
                    cap_rrov[nout_r]  <= u_rsr.o_roving;
                end
                nout_r <= nout_r + 1;
                if (cmp_en_r && (nout_r - base_r) < exp_n_r &&
                    !ref_match(cmp_ref_r, exp_vec_r[nout_r - base_r], out_din_r[23:0]))
                    mism_r <= mism_r + 1;
                if (out_din_r[31:24] !== ce_r[7:0]) stampbad_r <= stampbad_r + 1;
            end
        end
    end

    // ================= DUTs =================
    cordic_unprot_modes #(.MODE(MODE)) u_unp (
        .clk(clk), .rst(rst), .ce(dut_ce_u),
        .i_valid(dut_valid_u), .i_x(dut_x_u), .i_y(dut_y_u), .i_z(dut_z_u),
        .o_ready(dut_o_ready_u), .o_valid(dut_o_valid_u), .o_q0(dut_o_q0_u), .o_q1(dut_o_q1_u));

    cordic_tmr_modes_diag #(.MODE(MODE), .TRIM(1)) u_tmrd (
        .clk(clk), .rst(rst), .ce(dut_ce_t),
        .i_valid(dut_valid_t), .i_x(dut_x_t), .i_y(dut_y_t), .i_z(dut_z_t),
        .o_ready(dut_o_ready_t), .o_valid(dut_o_valid_t), .o_q0(dut_o_q0_t), .o_q1(dut_o_q1_t),
        .obs_clr(obs_clr_t), .obs_flags(obs_flags_t), .obs_dis(obs_dis_t), .obs_obs(obs_obs_t));

    cordic_rsr_modes #(.MODE(MODE), .R_MAX(2), .STOP_AT_RMAX(0), .NDEC(2), .SWEEPS(1),
                      .DWELL_FIXED(0)) u_rsr (
        .clk(clk), .rst(rst), .ce(dut_ce_r),
        .i_valid(dut_valid_r), .i_z(dut_z_r), .i_x(dut_x_r), .i_y(dut_y_r),
        .o_ready(dut_o_ready_r), .o_valid(dut_o_valid_r), .o_q0(dut_o_q0_r), .o_q1(dut_o_q1_r),
        .i_rsr_en(rsr_en_r), .i_dwell(rsr_dwell_r), .i_clear(rsr_clear_r),
        .i_force_mask(rsr_fmask_r), .i_force_load(rsr_fload_r),
        .o_mask(), .o_pos(), .o_cpos(), .o_roving(), .o_alarm(), .o_alarm_why(),
        .o_coll(), .o_mis());

    // obs_clr for the TMR-D observer: clear on each T run start (like the board's
    // dut_obs_clr = run_start).  obs_clr is a level here; the observer clears on
    // the clock(s) it is high -- pulsed by the do_run_t task instead.
    reg obs_clr_t_r;
    assign obs_clr_t = obs_clr_t_r;

    // ---- fault injection (xsim 2018.3 cannot bit-force a reg, so the whole q_x
    //      register is forced every negedge to a shadow = natural q_x with the
    //      target bit stuck.  Natural q_x == registered d_x: d_x is combinational
    //      on registered inputs and static between ce clocks, so sh_* tracks the
    //      unforced next-state exactly.  The stage signature sq_q is computed
    //      from d_x (not q_x), so it stays clean -- a pure datapath state fault.) ----
    reg [18:0] sh_tmr, sh_rsr;
    reg        frc_tmr, frc_rsr;
    always @(posedge clk) begin
        sh_tmr <= u_tmrd.gen_dom[0].gen_st[4].u_st.d_x;
        sh_rsr <= u_rsr.g_st[5].u_st.d_x;
    end
    always @(negedge clk) begin
        if (frc_tmr) force u_tmrd.gen_dom[0].gen_st[4].u_st.q_x =
                          {sh_tmr[18:11], 1'b1, sh_tmr[9:0]};
        if (frc_rsr) force u_rsr.g_st[5].u_st.q_x =
                          {sh_rsr[18:11], 1'b1, sh_rsr[9:0]};
    end

    // ================= run controllers =================
    cseu_run_modes #(.STIM_AW(16), .OUT_AW(16), .USE_READY(0),
                     .VEC_ROM_FILE(VEC_FILE), .ROM_AW(ROM_AW), .ROM_DEPTH(ROM_DEPTH)) u_run_u (
        .clk(clk), .rst(rst), .start(start_u), .start_addr(start_addr_u), .count(count_u),
        .out_base(out_base_u), .m(m_u), .drain(drain_u), .busy(busy_u), .done(done_u),
        .stim_addr(stim_addr_u), .stim_dout(stim_dout_u),
        .out_we(out_we_u), .out_addr(out_addr_u), .out_din(out_din_u),
        .dut_ce(dut_ce_u), .dut_valid(dut_valid_u),
        .dut_x(dut_x_u), .dut_y(dut_y_u), .dut_z(dut_z_u), .dut_o_ready(dut_o_ready_u),
        .dut_o_valid(dut_o_valid_u), .dut_o_q0(dut_o_q0_u), .dut_o_q1(dut_o_q1_u),
        .s_n_in(), .s_n_out(), .s_mismatch(), .s_lat_err(), .s_underflow(),
        .s_ce_count(), .s_clk_count(), .s_crc(), .s_fifo_ovf(), .s_out_ovf(), .s_out_words());

    cseu_run_modes #(.STIM_AW(16), .OUT_AW(16), .USE_READY(0),
                     .VEC_ROM_FILE(VEC_FILE), .ROM_AW(ROM_AW), .ROM_DEPTH(ROM_DEPTH)) u_run_t (
        .clk(clk), .rst(rst), .start(start_t), .start_addr(start_addr_t), .count(count_t),
        .out_base(out_base_t), .m(m_t), .drain(drain_t), .busy(busy_t), .done(done_t),
        .stim_addr(stim_addr_t), .stim_dout(stim_dout_t),
        .out_we(out_we_t), .out_addr(out_addr_t), .out_din(out_din_t),
        .dut_ce(dut_ce_t), .dut_valid(dut_valid_t),
        .dut_x(dut_x_t), .dut_y(dut_y_t), .dut_z(dut_z_t), .dut_o_ready(dut_o_ready_t),
        .dut_o_valid(dut_o_valid_t), .dut_o_q0(dut_o_q0_t), .dut_o_q1(dut_o_q1_t),
        .s_n_in(), .s_n_out(), .s_mismatch(), .s_lat_err(), .s_underflow(),
        .s_ce_count(), .s_clk_count(), .s_crc(), .s_fifo_ovf(), .s_out_ovf(), .s_out_words());

    cseu_run_modes #(.STIM_AW(16), .OUT_AW(16), .USE_READY(1),
                     .VEC_ROM_FILE(VEC_FILE), .ROM_AW(ROM_AW), .ROM_DEPTH(ROM_DEPTH)) u_run_r (
        .clk(clk), .rst(rst), .start(start_r), .start_addr(start_addr_r), .count(count_r),
        .out_base(out_base_r), .m(m_r), .drain(drain_r), .busy(busy_r), .done(done_r),
        .stim_addr(stim_addr_r), .stim_dout(stim_dout_r),
        .out_we(out_we_r), .out_addr(out_addr_r), .out_din(out_din_r),
        .dut_ce(dut_ce_r), .dut_valid(dut_valid_r),
        .dut_x(dut_x_r), .dut_y(dut_y_r), .dut_z(dut_z_r), .dut_o_ready(dut_o_ready_r),
        .dut_o_valid(dut_o_valid_r), .dut_o_q0(dut_o_q0_r), .dut_o_q1(dut_o_q1_r),
        .s_n_in(), .s_n_out(), .s_mismatch(), .s_lat_err(), .s_underflow(),
        .s_ce_count(), .s_clk_count(), .s_crc(), .s_fifo_ovf(), .s_out_ovf(), .s_out_words());

    // ================= helpers =================
    // fill exp_vec_<which> with vec_idx of every valid slot in [a, a+c); return count.
    // Sentinel encoding: stim word 16'hFFFF is a bubble; any other word IS the vec_idx.
    function automatic integer prep_exp(input integer which, input [15:0] a, input [15:0] c);
        integer i, nv;
        reg [15:0] w;
        nv = 0;
        for (i = 0; i < c; i = i + 1) begin
            case (which)
                0: w = stim_mem_u[a + i];
                1: w = stim_mem_t[a + i];
                default: w = stim_mem_r[a + i];
            endcase
            if (w != BUBBLE_SENTINEL) begin
                case (which)
                    0: exp_vec_u[nv] = w[15:0];
                    1: exp_vec_t[nv] = w[15:0];
                    default: exp_vec_r[nv] = w[15:0];
                endcase
                nv = nv + 1;
            end
        end
        return nv;
    endfunction

    task automatic do_run_u(input [15:0] a, input [15:0] c, input [7:0] m);
        begin
            nout_u = 0; base_u = 0; mism_u = 0; stampbad_u = 0; ce_u = 0;
            start_u = 1'b1; start_addr_u = a; count_u = c; out_base_u = 16'd0;
            m_u = m; drain_u = 16'd2048;
            @(posedge clk); start_u = 1'b0;
            wait (busy_u === 1'b1);
            wait (busy_u === 1'b0);
            repeat (4) @(posedge clk);
        end
    endtask
    task automatic do_run_t(input [15:0] a, input [15:0] c, input [7:0] m);
        begin
            nout_t = 0; base_t = 0; mism_t = 0; stampbad_t = 0; ce_t = 0;
            obs_clr_t_r = 1'b1;                    // clear observer for the new run
            @(posedge clk); obs_clr_t_r = 1'b0;
            start_t = 1'b1; start_addr_t = a; count_t = c; out_base_t = 16'd0;
            m_t = m; drain_t = 16'd2048;
            @(posedge clk); start_t = 1'b0;
            wait (busy_t === 1'b1);
            wait (busy_t === 1'b0);
            repeat (4) @(posedge clk);            // P_OBS=2 settle margin
        end
    endtask
    task automatic do_run_r(input [15:0] a, input [15:0] c, input [7:0] m);
        begin
            base_r = nout_r;                       // continue capture across Run A/B
            mism_r = 0; stampbad_r = 0; ce_r = 0;
            start_r = 1'b1; start_addr_r = a; count_r = c; out_base_r = 16'd0;
            m_r = m; drain_r = 16'd2048;
            @(posedge clk); start_r = 1'b0;
            wait (busy_r === 1'b1);
            wait (busy_r === 1'b0);
            repeat (4) @(posedge clk);
        end
    endtask

    // ================= checks =================
    integer k, bad7, bad712, nrunb, na7;
    integer t_lat, t_pause, t_evp, t_td, t_bi;
    initial begin
        // defaults for unused inputs
        start_u = 0; start_t = 0; start_r = 0;
        start_addr_u = 0; start_addr_t = 0; start_addr_r = 0;
        count_u = 0; count_t = 0; count_r = 0;
        out_base_u = 0; out_base_t = 0; out_base_r = 0;
        m_u = 1; m_t = 1; m_r = 1; drain_u = 0; drain_t = 0; drain_r = 0;
        cmp_en_u = 0; cmp_en_t = 0; cmp_en_r = 0;
        cmp_ref_u = 0; cmp_ref_t = 0; cmp_ref_r = 0;
        rsr_en_r = 0; rsr_dwell_r = 0; rsr_clear_r = 0; rsr_fmask_r = 13'd0; rsr_fload_r = 0;
        obs_clr_t_r = 0;
        frc_tmr = 1'b0; frc_rsr = 1'b0;
        nout_u = 0; nout_t = 0; nout_r = 0;
        base_u = 0; base_t = 0; base_r = 0;
        mism_u = 0; mism_t = 0; mism_r = 0;
        stampbad_u = 0; stampbad_t = 0; stampbad_r = 0;
        exp_n_u = 0; exp_n_t = 0; exp_n_r = 0;
        repeat (40) @(posedge clk);
        rst = 1'b0;
        repeat (10) @(posedge clk);

        // ---------- check 1: Unp-HV full lat14, m=1 ----------
        $display("[TB] === check 1: Unp full N_SLOTS_14 slots m=1 ===");
        exp_n_u = prep_exp(0, 16'd0, N_SLOTS_14);
        cmp_en_u = 1'b1; cmp_ref_u = 4'd12;
        do_run_u(16'd0, N_SLOTS_14, 8'd1);
        chk(nout_u == exp_n_u && exp_n_u == N_VALID_14, "c1 nout==N_VALID_14");
        chk(mism_u == 0, "c1 bit-exact vs REF[12]");
        chk(stampbad_u == 0, "c1 stamp unwrap");
        chk(u_run_u.s_underflow === 32'd0 && u_run_u.s_fifo_ovf === 1'b0 &&
            u_run_u.s_out_ovf === 1'b0, "c1 no under/ovf");
        chk(u_run_u.s_n_in === N_VALID_14 && u_run_u.s_n_out === N_VALID_14, "c1 n_in==n_out");
        cmp_en_u = 1'b0;

        // ---------- check 2: Unp-HV 4096 slots, m=3 ----------
        $display("[TB] === check 2: Unp 4096 slots m=3 ===");
        exp_n_u = prep_exp(0, 16'd0, 16'd4096);
        cmp_en_u = 1'b1; cmp_ref_u = 4'd12;
        do_run_u(16'd0, 16'd4096, 8'd3);
        chk(nout_u == exp_n_u && exp_n_u == 4096, "c2 nout==4096");
        chk(mism_u == 0, "c2 bit-exact vs REF[12]");
        chk(stampbad_u == 0, "c2 stamp unwrap");
        chk(u_run_u.s_underflow === 32'd0 && u_run_u.s_fifo_ovf === 1'b0 &&
            u_run_u.s_out_ovf === 1'b0, "c2 no under/ovf");
        cmp_en_u = 1'b0;

        // ---------- check 3: TMR-D healthy full ----------
        $display("[TB] === check 3: TMR-D healthy full ===");
        exp_n_t = prep_exp(1, 16'd0, N_SLOTS_14);
        cmp_en_t = 1'b1; cmp_ref_t = 4'd12;
        do_run_t(16'd0, N_SLOTS_14, 8'd1);
        chk(nout_t == exp_n_t && exp_n_t == N_VALID_14, "c3 nout==N_VALID_14");
        chk(mism_t == 0, "c3 bit-exact vs REF[12]");
        chk(stampbad_t == 0, "c3 stamp unwrap");
        chk(obs_flags_t === 14'd0, "c3 obs_flags==0");
        chk(obs_dis_t === 32'd0, "c3 obs_dis==0");
        chk(obs_obs_t === u_run_t.s_n_in && u_run_t.s_n_in === N_VALID_14,
            "c3 obs_obs==N_VALID_14");
        chk(u_run_t.s_underflow === 32'd0 && u_run_t.s_fifo_ovf === 1'b0 &&
            u_run_t.s_out_ovf === 1'b0, "c3 no under/ovf");
        cmp_en_t = 1'b0;

        // ---------- check 4: TMR-D fault, 2000 slots ----------
        $display("[TB] === check 4: TMR-D fault 2000 slots ===");
        exp_n_t = prep_exp(1, 16'd0, 16'd2000);
        cmp_en_t = 1'b1; cmp_ref_t = 4'd12;
        frc_tmr = 1'b1;
        do_run_t(16'd0, 16'd2000, 8'd1);
        frc_tmr = 1'b0;
        release u_tmrd.gen_dom[0].gen_st[4].u_st.q_x;
        $display("[TB] c4: nout=%0d exp=%0d mism=%0d flags=%h dis=%0d obs=%0d s_n_in=%0d",
                 nout_t, exp_n_t, mism_t, obs_flags_t, obs_dis_t, obs_obs_t, u_run_t.s_n_in);
        chk(nout_t == exp_n_t, "c4 nout==expected");
        chk(mism_t == 0, "c4 0 mismatches (masked)");
        chk(obs_flags_t[5] === 1'b1, "c4 obs_flags[5]==1");
        chk(obs_dis_t > 32'd0, "c4 obs_dis>0");
        chk(obs_obs_t === u_run_t.s_n_in, "c4 obs_obs==s_n_in");
        chk(stampbad_t == 0, "c4 stamp unwrap");
        cmp_en_t = 1'b0;

        // ---------- check 5: RSR rsr_en=0 full ----------
        $display("[TB] === check 5: RSR rsr_en=0 full ===");
        rsr_en_r = 0; rsr_dwell_r = 16; rsr_clear_r = 0; rsr_fmask_r = 13'd0; rsr_fload_r = 0;
        nout_r = 0; base_r = 0;
        exp_n_r = prep_exp(2, 16'd0, N_SLOTS_15);
        cmp_en_r = 1'b1; cmp_ref_r = 4'd13;
        do_run_r(16'd0, N_SLOTS_15, 8'd1);
        chk(nout_r == exp_n_r && exp_n_r == N_VALID_15, "c5 nout==N_VALID_15");
        chk(mism_r == 0, "c5 bit-exact vs REF[13]");
        chk(stampbad_r == 0, "c5 stamp unwrap");
        chk(u_rsr.o_mask === 13'd0, "c5 o_mask==0");
        chk(u_rsr.o_alarm === 1'b0, "c5 o_alarm==0");
        chk(u_run_r.s_underflow === 32'd0 && u_run_r.s_fifo_ovf === 1'b0 &&
            u_run_r.s_out_ovf === 1'b0, "c5 no under/ovf");
        cmp_en_r = 1'b0;

        // ---------- check 6: RSR rsr_en=1 dwell=16 full ----------
        $display("[TB] === check 6: RSR rsr_en=1 dwell=16 full ===");
        rsr_clear_r = 1'b1; repeat (4) @(posedge clk); rsr_clear_r = 1'b0;
        rsr_en_r = 1; rsr_dwell_r = 16;
        nout_r = 0; base_r = 0;
        exp_n_r = prep_exp(2, 16'd0, N_SLOTS_15);
        cmp_en_r = 1'b1; cmp_ref_r = 4'd12;
        do_run_r(16'd0, N_SLOTS_15, 8'd1);
        chk(nout_r == exp_n_r && exp_n_r == N_VALID_15, "c6 nout==N_VALID_15");
        chk(mism_r == 0, "c6 bit-exact vs REF[12]");
        chk(stampbad_r == 0, "c6 stamp unwrap");
        chk(u_rsr.o_mask === 13'd0, "c6 o_mask==0");
        chk(u_rsr.o_alarm === 1'b0, "c6 o_alarm==0");
        chk(u_run_r.s_n_in === N_VALID_15 && u_run_r.s_n_out === N_VALID_15,
            "c6 s_n_in==s_n_out==N_VALID_15");
        chk(u_run_r.s_underflow === 32'd0 && u_run_r.s_fifo_ovf === 1'b0 &&
            u_run_r.s_out_ovf === 1'b0, "c6 no under/ovf");
        cmp_en_r = 1'b0;

        // ---------- Clause-(i) timing constants (healthy rsr_en=1 run, check 6) ----------
        // Stamps are 8-bit (stamp_now[7:0]); real inter-output deltas are small, so
        // unwrap by adding 256 whenever the wrapped difference is < 1.
        //   LAT   = first output stamp - 1            (est_clk i=0 anchor)
        //   PAUSE = modal extra stamp delta at output indices i % 256 == 0
        //           (delta - 1 beyond the 1 clk/output cadence; 0 if none)
        //   EVP   = largest excess delta on the fault Run A of check 7 beyond
        //           (1 + PAUSE-at-that-index): the eviction dwell pause.
        //   WIN   = 3 + 14 = 17 (observer settle + latency margin, CR convention)
        begin : timing_meas
            integer ti, td, nb, n_extras, tmode, tbest, tcand;
            integer tex [0:255];
            integer tex_cnt [0:255];
            t_lat = -1; t_pause = -1; t_evp = -1;
            for (ti = 0; ti < 256; ti = ti + 1) tex_cnt[ti] = 0;
            if (nout_r > 1) begin
                t_lat = cap_r[0][31:24] - 1;
                nb = 0; n_extras = 0;
                for (ti = 1; ti < nout_r; ti = ti + 1) begin
                    td = cap_r[ti][31:24] - cap_r[ti-1][31:24];
                    if (td < 1) td = td + 256;
                    if ((ti % 256) == 0 && nb < 8192) begin
                        tex[nb] = td - 1; nb = nb + 1;
                        if (tex[nb-1] >= 0 && tex[nb-1] < 256) tex_cnt[tex[nb-1]] = tex_cnt[tex[nb-1]] + 1;
                    end
                end
                tmode = 0; tbest = -1;
                for (ti = 0; ti < 256; ti = ti + 1)
                    if (tex_cnt[ti] > tbest) begin tbest = tex_cnt[ti]; tmode = ti; end
                t_pause = (nb > 0) ? tmode : 0;
                $display("[TB] timing c6: LAT=%0d PAUSE=%0d (boundaries=%0d extras_mode=%0d)",
                         t_lat, t_pause, nb, tmode);
            end
        end

        // ---------- check 7: RSR fault, Run A + Run B (no clear) ----------
        $display("[TB] === check 7: RSR fault RunA+RunB ===");
        rsr_clear_r = 1'b1; repeat (4) @(posedge clk); rsr_clear_r = 1'b0;
        rsr_en_r = 1; rsr_dwell_r = 16;
        nout_r = 0; base_r = 0;
        exp_n_r = prep_exp(2, 16'd0, N_SLOTS_15);
        cmp_en_r = 1'b0;                       // no live compare; post-check below
        frc_rsr = 1'b1;
        do_run_r(16'd0, N_SLOTS_15, 8'd1);      // Run A (fault active)
        nrunb = nout_r;                         // Run A output count
        frc_rsr = 1'b0;
        release u_rsr.g_st[5].u_st.q_x;         // fault removed; Run B = recovery, no i_clear
        do_run_r(16'd0, N_SLOTS_15, 8'd1);      // Run B
        // post-check: last 8192 outputs of Run B.  P2 convention (tb_rsr_modes):
        // each output is compared against REF[n_act] with n_act from the
        // mask/roving sampled at that output (mask=0x20 & rov=1 & en=1 ->
        // n_act=11 -> REF[11]).  bad712 keeps the literal REF[12] count.
        bad7 = 0; bad712 = 0;
        for (k = nout_r - 8192; k < nout_r; k = k + 1) begin
            if (k >= nrunb) begin
                na7 = n_act_of(cap_rmask[k], cap_rrov[k], 1'b1);
                if (cap_r[k][23:0] !== ref_nact_word(na7, cap_rid[k])) begin
                    bad7 = bad7 + 1;
                    if (bad7 <= 6)
                        $display("[TB] c7 bad#%0d k=%0d vec=%0d n_act=%0d got=%06h exp=%06h mask=%h rov=%b",
                                 bad7, k, cap_rid[k], na7, cap_r[k][23:0],
                                 ref_nact_word(na7, cap_rid[k]), cap_rmask[k], cap_rrov[k]);
                end
                if (cap_r[k][23:0] !== ref12[cap_rid[k]][23:0]) bad712 = bad712 + 1;
            end
        end
        $display("[TB] c7: RunA_nout=%0d RunB_nout=%0d bad7_nact=%0d bad7_ref12=%0d mask=%h alarm=%b",
                 nrunb, nout_r - nrunb, bad7, bad712, u_rsr.o_mask, u_rsr.o_alarm);
        chk(nout_r - nrunb == exp_n_r, "c7 RunB nout==expected");
        chk(bad7 == 0, "c7 last 8192 of RunB bit-exact vs REF[n_act]");
        chk(u_rsr.o_mask === 13'h0020, "c7 o_mask==13'h0020");
        chk(u_rsr.o_alarm === 1'b0, "c7 o_alarm==0");
        chk(stampbad_r == 0, "c7 stamp unwrap");
        cmp_en_r = 1'b0;

        // ---------- EVP: extra pause on the fault Run A of check 7 ----------
        // cap_r[0..nrunb) are Run A outputs (fault active).  Excess delta beyond
        // (1 + PAUSE when the index sits on a 256 boundary) is the eviction stall.
        t_evp = 0;
        for (k = 1; k < nrunb; k = k + 1) begin
            t_td = cap_r[k][31:24] - cap_r[k-1][31:24];
            if (t_td < 1) t_td = t_td + 256;
            t_bi = 1 + ((k % 256) == 0 ? t_pause : 0);
            if (t_td - t_bi > t_evp) t_evp = t_td - t_bi;
        end

        $display("TIMING_CHECK mode=%c%c LAT=%0d PAUSE=%0d EVP=%0d WIN=%0d",
                 MODE[15:8], MODE[7:0], t_lat, t_pause, t_evp, 3 + 14);
        if (errors == 0) $display("TB_MODES_HARNESS PASS");
        else             $display("TB_MODES_HARNESS FAIL errors=%0d", errors);
        $finish;
    end
endmodule

//------------------------------------------------------------------------------
// tb_ad9653_axis.v                             SIMULATION ONLY - system testbench
//
// ad9653_model -> ad9653_axis_top (LVDS receive, frame alignment, bit reorder,
// AXI4-Stream master, Xilinx AXI4-Stream Data FIFO IP) -> AXI4-Stream sink.
//
// Self-checking.  The twelve verification items of the project are reported
// as CHECK 01 .. CHECK 12, followed by one RESULT line.
//
//   scoreboard 1 : every output beat is compared with the sample the ADC model
//                  really sent (index recovered from channel A) and with the
//                  four channel formulas; continuity is enforced unless the
//                  beat carries a tuser discontinuity flag
//   scoreboard 2 : every beat written into the FIFO (adc_clk) must come out of
//                  it (sys_clk) once, in order, with tdata/tlast/tuser intact
//------------------------------------------------------------------------------
`timescale 1ns / 1ps

module tb_ad9653_axis;

    parameter integer BITWISE_MODE = 0;        // 0: reg 0x21 = 0x30, 1: 0x20
    parameter real    T_SAMPLE_NS  = 8.0;      // 1/fs: 8.0 = 125 MSPS, 50.0 = 20 MSPS
    parameter real    SYS_CLK_NS   = 6.667;    // 150 MHz system clock
    parameter integer FIFO_DEPTH   = 1024;     // depth of the generated FIFO IP
    parameter integer IDELAY_INIT  = 5;        // centre of the eye in the unisim models

    //--------------------------------------------------------------------------
    // Clocks, reset, DUT
    //--------------------------------------------------------------------------
    reg         ref_clk    = 1'b0;
    reg         sys_clk    = 1'b0;
    reg         rst        = 1'b1;
    reg         pdwn       = 1'b0;
    reg         enable     = 1'b0;
    reg  [15:0] packet_len = 16'd16;
    reg  [8:0]  dly_ld     = 9'd0;
    reg  [4:0]  dly_tap    = 5'd0;

    wire        dco_p, dco_n, fco_p, fco_n;
    wire [3:0]  d0_p, d0_n, d1_p, d1_n;
    wire        adc_clk;
    wire        aligned;
    wire        dco_lost;
    wire [15:0] frame_err_cnt;
    wire [7:0]  slip_cnt;
    wire [31:0] overflow_cnt;
    wire [31:0] fifo_rd_count;
    wire [44:0] dly_tap_rb;

    wire [63:0] m_tdata;
    wire        m_tvalid;
    reg         m_tready = 1'b0;
    wire        m_tlast;
    wire [7:0]  m_tkeep;
    wire [1:0]  m_tuser;

    always #2.5 ref_clk = ~ref_clk;
    always #(SYS_CLK_NS / 2.0) sys_clk = ~sys_clk;

    ad9653_model #(
        .T_SAMPLE_NS  (T_SAMPLE_NS),
        .BITWISE_MODE (BITWISE_MODE),
        .T_LD_NS      (0.09)
    ) adc (
        .pdwn(pdwn), .dco_p(dco_p), .dco_n(dco_n), .fco_p(fco_p), .fco_n(fco_n),
        .d0_p(d0_p), .d0_n(d0_n), .d1_p(d1_p), .d1_n(d1_n)
    );

    ad9653_axis_top #(
        .BITWISE_MODE (BITWISE_MODE),
        .IDELAY_INIT  (IDELAY_INIT)
    ) dut (
        .dco_p(dco_p), .dco_n(dco_n), .fco_p(fco_p), .fco_n(fco_n),
        .d0_p(d0_p), .d0_n(d0_n), .d1_p(d1_p), .d1_n(d1_n),
        .ref_clk_200(ref_clk), .rst(rst), .sys_clk(sys_clk),
        .enable(enable), .packet_len(packet_len),
        .dly_ld(dly_ld), .dly_tap(dly_tap), .dly_tap_rb(dly_tap_rb),
        .aligned(aligned), .dco_lost(dco_lost), .frame_err_cnt(frame_err_cnt), .slip_cnt(slip_cnt),
        .overflow_cnt(overflow_cnt), .fifo_rd_count(fifo_rd_count),
        .adc_clk(adc_clk),
        .m_axis_tdata(m_tdata), .m_axis_tvalid(m_tvalid), .m_axis_tready(m_tready),
        .m_axis_tlast(m_tlast), .m_axis_tkeep(m_tkeep), .m_axis_tuser(m_tuser)
    );

    //--------------------------------------------------------------------------
    // Check bookkeeping
    //--------------------------------------------------------------------------
    integer chk_err [1:12];
    integer chk_idx;
    integer total_errors = 0;

    initial begin
        for (chk_idx = 1; chk_idx <= 12; chk_idx = chk_idx + 1) begin
            chk_err[chk_idx] = 0;
        end
    end

    task fail;
        input integer check_number;
        input [8*72:1] message;
        begin
            chk_err[check_number] = chk_err[check_number] + 1;
            total_errors = total_errors + 1;
            if (chk_err[check_number] <= 5) begin
                $display("ERROR %0t CHECK %0d: %0s", $time, check_number, message);
            end
        end
    endtask

    //--------------------------------------------------------------------------
    // What the ADC model sent
    //--------------------------------------------------------------------------
    reg [63:0] sent_mem   [0:65535];
    reg [63:0] sent_lanes [0:15];       // {D1 lanes D..A, D0 lanes D..A}
    integer    lane_ch;

    // Datasheet Figure 2 lane contents, first transmitted bit in [7]
    function [7:0] lane_of;
        input [15:0] sample;
        input integer lane;
        begin
            if (BITWISE_MODE != 0) begin
                if (lane == 1) begin
                    lane_of = {sample[15], sample[13], sample[11], sample[9],
                               sample[7],  sample[5],  sample[3],  sample[1]};
                end else begin
                    lane_of = {sample[14], sample[12], sample[10], sample[8],
                               sample[6],  sample[4],  sample[2],  sample[0]};
                end
            end else begin
                lane_of = (lane == 1) ? sample[15:8] : sample[7:0];
            end
        end
    endfunction

    reg [63:0] lanes_now;
    always @(adc.sample_start) begin
        sent_mem[adc.sample_idx % 65536] = adc.sample_bus;
        for (lane_ch = 0; lane_ch < 4; lane_ch = lane_ch + 1) begin
            lanes_now[8*lane_ch +: 8]      = lane_of(adc.sample_bus[16*lane_ch +: 16], 0);
            lanes_now[32 + 8*lane_ch +: 8] = lane_of(adc.sample_bus[16*lane_ch +: 16], 1);
        end
        sent_lanes[adc.sample_idx % 16] = lanes_now;
    end

    function integer lanes_known;
        input [63:0] value;
        integer k;
        begin
            lanes_known = 0;
            for (k = 0; k < 16; k = k + 1) begin
                if (sent_lanes[k] === value) begin
                    lanes_known = 1;
                end
            end
        end
    endfunction

    // Channel formulas, independent of the model
    function [15:0] expected_channel;
        input integer channel;
        input integer n;
        real angle;
        integer value;
        begin
            case (channel)
                0: value = n;
                1: value = 32768 + 64 * n;
                2: value = (n % 2) ? 21845 : 43690;
                default: begin
                    angle = 6.283185307179586 * (n % 64) / 64;
                    value = $rtoi(29491.0 * $sin(angle));
                end
            endcase
            expected_channel = value[15:0];
        end
    endfunction

    //--------------------------------------------------------------------------
    // CHECK 1 measurements at the ADC pins
    //--------------------------------------------------------------------------
    realtime t_dco_rise = 0, t_fco_rise = 0, t_adc_rise = 0;
    realtime dco_period = 0, fco_period = 0, adc_period = 0, fco_to_dco = 0;
    integer  dco_edges_in_frame = 0, dco_edges_per_frame = 0;
    reg      fco_pending = 1'b0;

    always @(posedge dco_p) begin
        dco_period = $realtime - t_dco_rise;
        t_dco_rise = $realtime;
        dco_edges_in_frame = dco_edges_in_frame + 1;
        if (fco_pending) begin
            fco_to_dco  = $realtime - t_fco_rise;
            fco_pending = 1'b0;
        end
    end

    always @(posedge fco_p) begin
        fco_period          = $realtime - t_fco_rise;
        t_fco_rise          = $realtime;
        dco_edges_per_frame = dco_edges_in_frame;
        dco_edges_in_frame  = 0;
        fco_pending         = 1'b1;
    end

    always @(posedge adc_clk) begin
        adc_period = $realtime - t_adc_rise;
        t_adc_rise = $realtime;
    end

    //--------------------------------------------------------------------------
    // adc_clk domain monitors: BITSLIP, lane words, master -> FIFO interface
    //--------------------------------------------------------------------------
    wire        mst_tvalid = dut.adc_tvalid;
    wire        mst_tready = dut.adc_tready;
    wire [66:0] mst_word   = {dut.adc_tuser, dut.adc_tlast, dut.adc_tdata};
    wire        mst_resetn = dut.adc_aresetn;

    integer    bitslip_pulses  = 0;
    reg        bitslip_q       = 1'b0;
    integer    lane_checks     = 0;
    integer    lane_mismatches = 0;
    reg        lane_check_en   = 1'b0;

    reg        mst_stall_q     = 1'b0;
    reg [66:0] mst_held_q      = 67'd0;
    integer    mst_beats       = 0;
    integer    mst_stalls      = 0;

    reg [66:0] q_mem [0:8191];
    integer    q_wr = 0;
    integer    q_rd = 0;

    always @(posedge adc_clk) begin
        bitslip_q <= dut.u_master.bitslip;
        if (dut.u_master.bitslip === 1'b1) begin
            bitslip_pulses = bitslip_pulses + 1;
            if (bitslip_q === 1'b1) begin
                fail(4, "BITSLIP wider than one adc_clk cycle");
            end
        end

        if (lane_check_en) begin
            lane_checks = lane_checks + 1;
            if ((dut.u_master.u_lvds_rx.fco_word !== 8'hF0) ||
                !lanes_known({dut.u_master.u_lvds_rx.d1_word, dut.u_master.u_lvds_rx.d0_word})) begin
                lane_mismatches = lane_mismatches + 1;
            end
        end

        if (mst_stall_q && mst_resetn) begin
            if (mst_tvalid !== 1'b1) begin
                fail(8, "master: tvalid dropped while tready low");
            end else if (mst_word !== mst_held_q) begin
                fail(8, "master: tdata/tlast/tuser changed while tready low");
            end
        end
        mst_stall_q <= (mst_tvalid === 1'b1) && (mst_tready !== 1'b1) && mst_resetn;
        mst_held_q  <= mst_word;
        if ((mst_tvalid === 1'b1) && (mst_tready !== 1'b1) && mst_resetn) begin
            mst_stalls = mst_stalls + 1;
        end

        if ((mst_tvalid === 1'b1) && (mst_tready === 1'b1) && mst_resetn) begin
            mst_beats = mst_beats + 1;
            q_mem[q_wr % 8192] = mst_word;
            q_wr = q_wr + 1;
        end
    end

    //--------------------------------------------------------------------------
    // sys_clk domain: sink and output monitor
    //--------------------------------------------------------------------------
    integer ready_mode    = 0;     // 0 always, 1 random, 2 never, 3 bursts
    integer ready_percent = 90;
    integer burst_cnt     = 0;

    always @(posedge sys_clk) begin
        burst_cnt <= (burst_cnt == 1999) ? 0 : burst_cnt + 1;
        case (ready_mode)
            0:       m_tready <= 1'b1;
            1:       m_tready <= (($random & 32'h7FFFFFFF) % 100) < ready_percent;
            3:       m_tready <= (burst_cnt >= 300);
            default: m_tready <= 1'b0;
        endcase
    end

    integer    beats          = 0;
    integer    packets        = 0;
    integer    beats_in_pkt   = 0;
    integer    mon_len        = 16;
    integer    gap_total      = 0;
    integer    ovf_flags      = 0;
    integer    ferr_flags     = 0;
    integer    out_stalls     = 0;
    integer    max_fifo_level = 0;
    integer    prev_idx       = 0;
    integer    first_idx      = -1;
    integer    cand_idx;
    integer    ch;
    reg        have_prev      = 1'b0;
    reg        allow_jump     = 1'b0;
    reg        last_was_tlast = 1'b0;
    reg        mon_mask       = 1'b0;    // set by the reset test
    reg        show_beats     = 1'b0;
    integer    shown          = 0;

    reg        out_stall_q    = 1'b0;
    reg [74:0] out_held_q     = 75'd0;

    always @(posedge sys_clk) begin
        if (out_stall_q && !mon_mask) begin
            if (m_tvalid !== 1'b1) begin
                fail(8, "FIFO output: tvalid dropped while tready low");
            end else if ({m_tuser, m_tlast, m_tkeep, m_tdata} !== out_held_q) begin
                fail(8, "FIFO output: payload changed while tready low");
            end
        end
        out_stall_q <= (m_tvalid === 1'b1) && !m_tready && !mon_mask;
        out_held_q  <= {m_tuser, m_tlast, m_tkeep, m_tdata};
        if ((m_tvalid === 1'b1) && !m_tready) begin
            out_stalls = out_stalls + 1;
        end
        if ($signed(fifo_rd_count) > max_fifo_level) begin
            max_fifo_level = fifo_rd_count;
        end

        if ((m_tvalid === 1'b1) && m_tready) begin
            beats        = beats + 1;
            beats_in_pkt = beats_in_pkt + 1;

            // FIFO pass-through scoreboard
            if (q_rd == q_wr) begin
                fail(10, "FIFO produced a beat that was never written");
            end else begin
                if (q_mem[q_rd % 8192] !== {m_tuser, m_tlast, m_tdata}) begin
                    fail(10, "FIFO output differs from the beat written (data, tlast or tuser)");
                end
                q_rd = q_rd + 1;
            end

            // Which ADC sample is this?  Channel A carries the index mod 65536.
            cand_idx = (adc.sample_idx / 65536) * 65536 + m_tdata[15:0];
            if (cand_idx > adc.sample_idx) begin
                cand_idx = cand_idx - 65536;
            end

            if (sent_mem[cand_idx % 65536] !== m_tdata) begin
                fail(7, "tdata is not a sample the ADC model sent");
                fail(5, "lane words were not merged into the transmitted sample");
            end
            for (ch = 0; ch < 4; ch = ch + 1) begin
                if (m_tdata[16*ch +: 16] !== expected_channel(ch, cand_idx)) begin
                    fail(6, "channel value differs from its test pattern");
                end
            end
            if (m_tkeep !== 8'hFF) begin
                fail(7, "tkeep is not 8'hFF");
            end

            if (have_prev && !allow_jump) begin
                if (m_tuser != 2'b00) begin
                    if (cand_idx <= prev_idx) begin
                        fail(7, "flagged discontinuity goes backwards");
                    end
                    if (m_tuser == 2'b01) begin
                        gap_total = gap_total + (cand_idx - prev_idx - 1);
                    end
                end else if (cand_idx != prev_idx + 1) begin
                    fail(7, "samples missing or repeated without a tuser flag");
                end
            end
            if (m_tuser[0]) ovf_flags  = ovf_flags + 1;
            if (m_tuser[1]) ferr_flags = ferr_flags + 1;

            if (mon_len != 0) begin
                if (m_tlast && (beats_in_pkt != mon_len)) begin
                    fail(9, "tlast on the wrong beat");
                end
                if (!m_tlast && (beats_in_pkt >= mon_len)) begin
                    fail(9, "tlast missing at the end of a packet");
                end
            end else if (m_tlast) begin
                fail(9, "tlast although packet_len = 0");
            end
            if (m_tlast) begin
                packets      = packets + 1;
                beats_in_pkt = 0;
            end

            if (show_beats && (shown < 6)) begin
                $display("      beat %0d: sample %0d  A=%h B=%h C=%h D=%h  tlast=%b tuser=%b",
                         shown, cand_idx, m_tdata[15:0], m_tdata[31:16], m_tdata[47:32],
                         m_tdata[63:48], m_tlast, m_tuser);
                shown = shown + 1;
            end

            if (first_idx < 0) begin
                first_idx = cand_idx;
            end
            last_was_tlast = m_tlast;
            prev_idx       = cand_idx;
            have_prev      = 1'b1;
            allow_jump     = 1'b0;
        end
    end

    // Per-channel view of the output stream, for the waveform window
    wire        [15:0] out_ch_a = m_tdata[15:0];
    wire        [15:0] out_ch_b = m_tdata[31:16];
    wire        [15:0] out_ch_c = m_tdata[47:32];
    wire signed [15:0] out_ch_d = m_tdata[63:48];

    //--------------------------------------------------------------------------
    // Helpers
    //--------------------------------------------------------------------------
    function near;
        input real value;
        input real target;
        begin
            near = (value > target - 0.002) && (value < target + 0.002);
        end
    endfunction

    // Times of the events shown in the waveform screenshots
    integer ev_bitslip = 0;
    integer ev_aligned = 0;
    integer ev_ferr    = 0;
    integer ev_tuser   = 0;
    reg     ev_beat    = 1'b0;
    reg     ev_drop    = 1'b0;
    reg     ev_align_q = 1'b0;

    always @(posedge adc_clk) begin
        if ((dut.u_master.bitslip === 1'b1) && (ev_bitslip < 1)) begin
            ev_bitslip = ev_bitslip + 1;
            $display("EVENT first_bitslip %0.3f ns", $realtime);
        end
        if ((dut.u_master.aligned === 1'b1) && !ev_align_q && (ev_aligned < 2)) begin
            ev_aligned = ev_aligned + 1;
            $display("EVENT aligned %0.3f ns", $realtime);
        end
        ev_align_q <= (dut.u_master.aligned === 1'b1);
        if ((dut.u_master.frame_err === 1'b1) && (ev_ferr < 2)) begin
            ev_ferr = ev_ferr + 1;
            $display("EVENT frame_err %0.3f ns", $realtime);
        end
        if ((mst_tvalid === 1'b1) && !ev_beat) begin
            ev_beat = 1'b1;
            $display("EVENT first_master_beat %0.3f ns", $realtime);
        end
        if ((dut.u_master.overflow_cnt == 32'd1) && !ev_drop) begin
            ev_drop = 1'b1;
            $display("EVENT first_drop %0.3f ns", $realtime);
        end
    end

    always @(posedge sys_clk) begin
        if ((m_tvalid === 1'b1) && m_tready && (m_tuser != 2'b00) && (ev_tuser < 3)) begin
            ev_tuser = ev_tuser + 1;
            $display("EVENT tuser_beat %0.3f ns tuser=%b", $realtime, m_tuser);
        end
    end

    always @(posedge rst) begin
        if ($realtime > 1.0) begin
            $display("EVENT reset %0.3f ns", $realtime);
        end
    end

    task mark_phase;
        input [8*4:1] name;
        begin
            $display("PHASE %0s starts at %0.3f us", name, $realtime / 1000.0);
        end
    endtask

    task wait_aligned;
        input integer max_cycles;
        integer cycles;
        begin
            cycles = 0;
            while ((aligned !== 1'b1) && (cycles < max_cycles)) begin
                @(posedge sys_clk);
                cycles = cycles + 1;
            end
            if (aligned !== 1'b1) begin
                fail(3, "frame alignment not reached");
            end
        end
    endtask

    task wait_beats;
        input integer count;
        integer target;
        integer guard;
        begin
            target = beats + count;
            guard  = 0;
            while ((beats < target) && (guard < 40 * count + 20000)) begin
                @(posedge sys_clk);
                guard = guard + 1;
            end
            if (beats < target) begin
                fail(7, "stream stopped: expected beats did not arrive");
            end
        end
    endtask

    task wait_idle;
        integer quiet;
        integer guard;
        begin
            quiet = 0;
            guard = 0;
            while ((quiet < 300) && (guard < 200000)) begin
                @(posedge sys_clk);
                guard = guard + 1;
                quiet = (m_tvalid === 1'b1) ? 0 : quiet + 1;
            end
        end
    endtask

    task start_stream;
        input integer length;
        begin
            @(posedge sys_clk);
            packet_len  <= length;
            mon_len      = length;
            beats_in_pkt = 0;
            allow_jump   = 1'b1;
            repeat (4) @(posedge sys_clk);
            enable <= 1'b1;
        end
    endtask

    task stop_stream;
        begin
            @(posedge sys_clk);
            enable <= 1'b0;
            wait_idle;
        end
    endtask

    //--------------------------------------------------------------------------
    // Test sequence
    //--------------------------------------------------------------------------
    integer mark;
    integer mark_beats;
    integer mark_ferr;
    integer mark_flags;
    integer mark_slips;
    integer phase;
    integer guard;
    integer reset_idx;
    integer tready_rise_cycles;

    initial begin
        $display("tb_ad9653_axis: BITWISE_MODE=%0d  fs=%.2f MSPS  sys_clk=%.3f ns  FIFO depth=%0d  IDELAY tap=%0d",
                 BITWISE_MODE, 1000.0 / T_SAMPLE_NS, SYS_CLK_NS, FIFO_DEPTH, IDELAY_INIT);

        // ---- T1: reset, clocks ------------------------------------------------
        mark_phase("T1");
        #300;
        rst = 1'b0;
        wait (dut.adc_aresetn === 1'b1);
        tready_rise_cycles = 0;
        while ((dut.adc_tready !== 1'b1) && (tready_rise_cycles < 2000)) begin
            @(posedge adc_clk);
            tready_rise_cycles = tready_rise_cycles + 1;
        end
        wait_aligned(20000);
        repeat (50) @(posedge sys_clk);

        if (!near(dco_period, T_SAMPLE_NS / 4.0))   fail(1, "DCO period is not tSAMPLE/4");
        if (!near(fco_period, T_SAMPLE_NS))         fail(1, "FCO period is not tSAMPLE");
        if (dco_edges_per_frame != 4)               fail(1, "not four DCO cycles per FCO cycle");
        if (!near(fco_to_dco, T_SAMPLE_NS / 16.0))  fail(1, "DCO edge is not tSAMPLE/16 after the FCO edge");
        if (!near(adc_period, T_SAMPLE_NS))         fail(1, "adc_clk is not DCO/4");
        $display("T1  DCO %.3f ns, FCO %.3f ns, %0d DCO cycles per frame, FCO->DCO %.3f ns, adc_clk %.3f ns",
                 dco_period, fco_period, dco_edges_per_frame, fco_to_dco, adc_period);
        $display("    FIFO s_axis_tready high %0d adc_clk cycles after the adc reset was released",
                 tready_rise_cycles);

        // ---- T2: deserialisation, alignment, BITSLIP --------------------------
        mark_phase("T2");
        lane_check_en = 1'b1;
        repeat (300) @(posedge adc_clk);
        lane_check_en = 1'b0;
        @(posedge adc_clk);
        if (lane_mismatches != 0)         fail(2, "deserialised lane words differ from the transmitted words");
        if (dut.u_master.u_lvds_rx.fco_word !== 8'hF0) fail(3, "FCO word is not 8'hF0 after alignment");
        if (slip_cnt > 8)                 fail(4, "more than 8 BITSLIP pulses were needed");
        if (bitslip_pulses != slip_cnt)   fail(4, "BITSLIP pulse count differs from slip_cnt");
        $display("T2  aligned: fco_word=%h after %0d BITSLIP pulses; %0d lane-word sets checked, %0d wrong",
                 dut.u_master.u_lvds_rx.fco_word, slip_cnt, lane_checks, lane_mismatches);

        // ---- T3: streaming, sink always ready ---------------------------------
        mark_phase("T3");
        ready_mode = 0;
        show_beats = 1'b1;
        start_stream(16);
        wait_beats(2000);
        show_beats = 1'b0;
        if (overflow_cnt != 0) fail(11, "samples dropped although the sink was always ready");
        $display("T3  %0d beats, %0d packets of 16, first sample index %0d, overflow_cnt=%0d",
                 beats, packets, first_idx, overflow_cnt);

        // ---- T4: backpressure that the FIFO must absorb -----------------------
        mark_phase("T4");
        mark       = out_stalls;
        ready_mode = 1;
        ready_percent = 90;
        wait_beats(12000);
        ready_mode = 3;
        wait_beats(12000);
        ready_mode = 0;
        wait_beats(2000);
        if (out_stalls == mark)  fail(8, "no backpressure was applied");
        if (overflow_cnt != 0)   fail(11, "samples dropped although the FIFO never filled");
        $display("T4  random and burst backpressure: %0d stalled cycles, peak FIFO level %0d, overflow_cnt=%0d",
                 out_stalls - mark, max_fifo_level, overflow_cnt);

        // ---- T5: overflow -----------------------------------------------------
        mark_phase("T5");
        mark       = mst_stalls;
        ready_mode = 2;
        guard      = 0;
        while ((dut.u_master.overflow_cnt < 300) && (guard < 100000)) begin
            @(posedge sys_clk);
            guard = guard + 1;
        end
        ready_mode = 0;
        wait_beats(FIFO_DEPTH + 3000);
        repeat (40) @(posedge sys_clk);
        if (overflow_cnt == 0)           fail(11, "overflow was not detected");
        if (gap_total != overflow_cnt)   fail(11, "overflow_cnt differs from the number of missing samples");
        if (ovf_flags < 1)               fail(11, "no beat was marked with tuser[0]");
        if (mst_stalls == mark)          fail(8, "master never saw tready low");
        $display("T5  sink stalled: %0d samples missing in the stream, overflow_cnt=%0d, %0d beats flagged tuser[0], peak FIFO level %0d",
                 gap_total, overflow_cnt, ovf_flags, max_fifo_level);

        // ---- T6: packet framing -----------------------------------------------
        mark_phase("T6");
        stop_stream;
        if (!last_was_tlast)    fail(9, "stream did not stop on a packet boundary");
        if (mst_beats != beats) fail(10, "beats written into the FIFO and read from it differ");
        $display("T6  enable low: last beat had tlast; %0d beats written to the FIFO, %0d read",
                 mst_beats, beats);
        mark       = packets;
        mark_beats = beats;
        start_stream(100);
        wait_beats(1000);
        stop_stream;
        if (packets - mark < 10)                        fail(9, "expected at least ten 100-beat packets");
        if (beats - mark_beats != 100 * (packets - mark)) fail(9, "beats are not a whole number of 100-beat packets");
        $display("    packet_len=100: %0d beats in %0d packets", beats - mark_beats, packets - mark);
        mark = packets;
        start_stream(1);
        wait_beats(50);
        stop_stream;
        if (packets - mark < 50) fail(9, "packet_len=1 should set tlast on every beat");
        $display("    packet_len=1  : tlast on every beat (%0d packets)", packets - mark);
        mark = packets;
        start_stream(0);
        wait_beats(200);
        stop_stream;
        if (packets != mark) fail(9, "tlast seen with packet_len=0");
        $display("    packet_len=0  : 200 beats, no tlast");

        // ---- T7: frame slips while streaming ----------------------------------
        mark_phase("T7");
        start_stream(16);
        wait_beats(200);
        for (phase = 0; phase < 8; phase = phase + 1) begin
            mark_ferr  = frame_err_cnt;
            mark_flags = ferr_flags;
            mark_slips = slip_cnt;
            adc.slip_req = 1'b1;
            wait (!adc.slip_req);
            guard = 0;
            while ((frame_err_cnt == mark_ferr) && (guard < 5000)) begin
                @(posedge sys_clk);
                guard = guard + 1;
            end
            wait_aligned(20000);
            wait_beats(400);
            if (frame_err_cnt != mark_ferr + 1) fail(3, "frame error not counted exactly once");
            if (ferr_flags == mark_flags)       fail(12, "no beat marked tuser[1] after re-alignment");
            if (slip_cnt == mark_slips)         fail(4, "no BITSLIP after the frame moved");
            $display("T7  ADC frame moved by one bit (%0d/8): frame_err_cnt=%0d, %0d BITSLIP pulses, stream resumed",
                     phase + 1, frame_err_cnt, slip_cnt - mark_slips);
        end

        // ---- T8: ADC power-down and restart -----------------------------------
        mark_phase("T8");
        mark_ferr  = frame_err_cnt;
        mark_flags = ferr_flags;
        pdwn = 1'b1;
        #600;
        if (dco_lost !== 1'b1) fail(12, "dco_lost not raised while the DCO was stopped");
        if (aligned !== 1'b0)  fail(12, "aligned still high while the DCO was stopped");
        pdwn = 1'b0;
        #200;
        wait_aligned(20000);
        wait_beats(1000);
        if (dco_lost !== 1'b0)              fail(12, "dco_lost still high after the DCO restarted");
        if (frame_err_cnt != mark_ferr + 1) fail(12, "DCO interruption not counted as one alignment loss");
        if (ferr_flags == mark_flags)       fail(12, "no beat marked tuser[1] after the DCO interruption");
        $display("T8  ADC outputs stopped for 0.6 us: dco_lost raised, receiver re-aligned, frame_err_cnt=%0d, stream resumed clean",
                 frame_err_cnt);

        // ---- T9: reset with the sink stalled, then recovery -------------------
        mark_phase("T9");
        ready_mode = 2;
        repeat (300) @(posedge sys_clk);
        mon_mask = 1'b1;
        rst      = 1'b1;
        #400;
        if (aligned !== 1'b0)  fail(12, "aligned still high during reset");
        if (m_tvalid === 1'b1) fail(12, "FIFO output still valid during reset");
        @(posedge sys_clk);
        enable <= 1'b0;
        #100;
        reset_idx = adc.sample_idx;
        q_rd      = q_wr;
        rst       = 1'b0;
        wait (dut.adc_aresetn === 1'b1);
        wait_aligned(20000);
        repeat (100) @(posedge sys_clk);
        if (overflow_cnt != 0)  fail(12, "overflow_cnt not cleared by reset");
        if (frame_err_cnt != 0) fail(12, "frame_err_cnt not cleared by reset");
        if (m_tvalid === 1'b1)  fail(12, "data left in the FIFO after reset");
        ready_mode = 0;
        mon_mask   = 1'b0;
        have_prev  = 1'b0;
        first_idx  = -1;
        gap_total  = 0;
        start_stream(16);
        wait_beats(2000);
        if (first_idx < reset_idx) fail(12, "sample from before the reset came out after it");
        if (overflow_cnt != 0)     fail(12, "samples dropped after reset recovery");
        $display("T9  reset while stalled: aligned and tvalid dropped, counters cleared, re-aligned with %0d BITSLIP pulses, stream clean",
                 slip_cnt);
        stop_stream;

        // ---- Summary ----------------------------------------------------------
        $display("");
        $display("CHECK 01 %0s  DCO / FCO relationship",              chk_err[1]  ? "FAIL" : "PASS");
        $display("CHECK 02 %0s  LVDS deserialisation",                chk_err[2]  ? "FAIL" : "PASS");
        $display("CHECK 03 %0s  frame alignment",                     chk_err[3]  ? "FAIL" : "PASS");
        $display("CHECK 04 %0s  BITSLIP operation",                   chk_err[4]  ? "FAIL" : "PASS");
        $display("CHECK 05 %0s  D0/D1 lane merge",                    chk_err[5]  ? "FAIL" : "PASS");
        $display("CHECK 06 %0s  16-bit channel reconstruction",       chk_err[6]  ? "FAIL" : "PASS");
        $display("CHECK 07 %0s  64-bit AXI4-Stream output",           chk_err[7]  ? "FAIL" : "PASS");
        $display("CHECK 08 %0s  tvalid/tready handshake",             chk_err[8]  ? "FAIL" : "PASS");
        $display("CHECK 09 %0s  packets and tlast",                   chk_err[9]  ? "FAIL" : "PASS");
        $display("CHECK 10 %0s  FIFO clock-domain crossing",          chk_err[10] ? "FAIL" : "PASS");
        $display("CHECK 11 %0s  overflow detection",                  chk_err[11] ? "FAIL" : "PASS");
        $display("CHECK 12 %0s  reset and recovery",                  chk_err[12] ? "FAIL" : "PASS");
        $display("TOTALS   %0d beats checked, %0d packets, %0d beats through the FIFO scoreboard",
                 beats, packets, q_rd);
        if (total_errors == 0) begin
            $display("RESULT tb_ad9653_axis (BITWISE_MODE=%0d, FIFO %0d, %.2f MSPS): PASS",
                     BITWISE_MODE, FIFO_DEPTH, 1000.0 / T_SAMPLE_NS);
        end else begin
            $display("RESULT tb_ad9653_axis (BITWISE_MODE=%0d, FIFO %0d, %.2f MSPS): FAIL (%0d errors)",
                     BITWISE_MODE, FIFO_DEPTH, 1000.0 / T_SAMPLE_NS, total_errors);
        end
        $finish;
    end

    initial begin
        #20000000;
        $display("RESULT tb_ad9653_axis: FAIL (timeout)");
        $finish;
    end

endmodule

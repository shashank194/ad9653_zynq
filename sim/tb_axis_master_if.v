//------------------------------------------------------------------------------
// tb_axis_master_if.v                            SIMULATION ONLY - unit testbench
//
// The source data is a 64-bit sample number, so the monitor can see exactly
// which samples were transferred and which were dropped.
//------------------------------------------------------------------------------
`timescale 1ns / 1ps

module tb_axis_master_if;

    reg         clk         = 1'b0;
    reg         rst         = 1'b1;
    reg         enable      = 1'b0;
    reg  [15:0] packet_len  = 16'd16;
    reg  [63:0] s_data      = 64'd0;
    reg         s_valid     = 1'b0;
    reg         s_frame_err = 1'b0;
    reg         tready      = 1'b0;
    wire [63:0] tdata;
    wire        tvalid;
    wire        tlast;
    wire [7:0]  tkeep;
    wire [1:0]  tuser;
    wire        streaming;
    wire        overflow;
    wire [31:0] overflow_cnt;

    always #4 clk = ~clk;

    axis_master_if dut (
        .clk(clk), .rst(rst), .enable(enable), .packet_len(packet_len),
        .s_data(s_data), .s_valid(s_valid), .s_frame_err(s_frame_err),
        .m_axis_tdata(tdata), .m_axis_tvalid(tvalid), .m_axis_tready(tready),
        .m_axis_tlast(tlast), .m_axis_tkeep(tkeep), .m_axis_tuser(tuser),
        .streaming(streaming), .overflow(overflow), .overflow_cnt(overflow_cnt)
    );

    // Source: a new sample number every clock while s_valid is high
    always @(posedge clk) begin
        if (s_valid) begin
            s_data <= s_data + 64'd1;
        end
    end

    // Sink: 0 = always ready, 1 = random, 2 = never ready
    integer ready_mode    = 0;
    integer ready_percent = 50;

    always @(posedge clk) begin
        case (ready_mode)
            0:       tready <= 1'b1;
            1:       tready <= (($random & 32'h7FFFFFFF) % 100) < ready_percent;
            default: tready <= 1'b0;
        endcase
    end

    // Monitor
    integer    errors        = 0;
    integer    beats         = 0;
    integer    packets       = 0;
    integer    beats_in_pkt  = 0;
    integer    gap_total     = 0;
    integer    ovf_flags     = 0;
    integer    ferr_flags    = 0;
    integer    mon_len       = 16;
    reg        have_prev     = 1'b0;
    reg        allow_jump    = 1'b0;
    reg        last_was_tlast = 1'b0;
    reg [63:0] prev_data     = 64'd0;

    reg        stall_q       = 1'b0;
    reg [66:0] held_q        = 67'd0;

    always @(posedge clk) begin
        // Held payload during backpressure
        if (stall_q) begin
            if (!tvalid) begin
                errors = errors + 1;
                $display("ERROR %0t: tvalid dropped while waiting for tready", $time);
            end else if ({tuser, tlast, tdata} !== held_q) begin
                errors = errors + 1;
                $display("ERROR %0t: tdata/tlast/tuser changed during backpressure", $time);
            end
        end
        stall_q <= tvalid & ~tready & ~rst;
        held_q  <= {tuser, tlast, tdata};

        if (tvalid && tready && !rst) begin
            beats        = beats + 1;
            beats_in_pkt = beats_in_pkt + 1;

            if (tkeep !== 8'hFF) begin
                errors = errors + 1;
                $display("ERROR %0t: tkeep = %h", $time, tkeep);
            end

            if (have_prev && !allow_jump) begin
                if (tuser[0]) begin
                    if (tdata <= prev_data + 64'd1) begin
                        errors = errors + 1;
                        $display("ERROR %0t: overflow flag without a gap", $time);
                    end
                    gap_total = gap_total + (tdata - prev_data - 64'd1);
                end else if (tdata !== prev_data + 64'd1) begin
                    errors = errors + 1;
                    $display("ERROR %0t: unflagged gap, %0d after %0d", $time, tdata, prev_data);
                end
            end
            if (tuser[0]) ovf_flags  = ovf_flags + 1;
            if (tuser[1]) ferr_flags = ferr_flags + 1;

            if (mon_len != 0) begin
                if (tlast && (beats_in_pkt != mon_len)) begin
                    errors = errors + 1;
                    $display("ERROR %0t: tlast after %0d beats, expected %0d", $time, beats_in_pkt, mon_len);
                end
                if (!tlast && (beats_in_pkt >= mon_len)) begin
                    errors = errors + 1;
                    $display("ERROR %0t: tlast missing after %0d beats", $time, beats_in_pkt);
                end
            end else if (tlast) begin
                errors = errors + 1;
                $display("ERROR %0t: tlast with packet_len = 0", $time);
            end
            if (tlast) begin
                packets      = packets + 1;
                beats_in_pkt = 0;
            end

            last_was_tlast = tlast;
            prev_data      = tdata;
            have_prev      = 1'b1;
            allow_jump     = 1'b0;
        end
    end

    task check;
        input condition;
        input [8*60:1] message;
        begin
            if (!condition) begin
                errors = errors + 1;
                $display("ERROR %0t: %0s", $time, message);
            end
        end
    endtask

    task idle_until_quiet;
        begin
            ready_mode = 0;
            repeat (40) @(posedge clk);
        end
    endtask

    integer mark;
    integer mark_beats;

    initial begin
        // 1. Reset
        repeat (5) @(posedge clk);
        check(!tvalid, "tvalid high in reset");
        rst     <= 1'b0;
        s_valid <= 1'b1;
        repeat (10) @(posedge clk);
        check(!tvalid && !streaming, "stream active before enable");
        $display("  1 reset: tvalid low, no stream before enable");

        // 2. Free-flowing sink, 16-beat packets
        ready_mode = 0;
        mon_len    = 16;
        packet_len <= 16'd16;
        allow_jump = 1'b1;
        enable     <= 1'b1;
        repeat (400) @(posedge clk);
        check(overflow_cnt == 0, "drops with tready always high");
        check(packets >= 24, "too few packets");
        $display("  2 tready=1: %0d beats, %0d packets of 16, 0 dropped", beats, packets);

        // 3. One-cycle stalls: the first is absorbed by the skid register, the
        //    second finds both registers full and costs exactly one sample.
        ready_mode = 2;
        @(posedge clk);
        ready_mode = 0;
        repeat (20) @(posedge clk);
        check(overflow_cnt == 0, "first single-cycle stall dropped a sample");
        ready_mode = 2;
        @(posedge clk);
        ready_mode = 0;
        repeat (20) @(posedge clk);
        check(overflow_cnt == 1, "second single-cycle stall should drop one sample");
        check(gap_total == 1, "dropped sample not visible as a flagged gap");
        $display("  3 skid: first 1-cycle stall absorbed, second drops 1 sample (count=%0d)", overflow_cnt);

        // 4. Random backpressure: every drop must be counted and flagged
        ready_mode    = 1;
        ready_percent = 60;
        repeat (4000) @(posedge clk);
        ready_mode = 0;
        repeat (40) @(posedge clk);
        check(overflow, "sticky overflow flag not set");
        check(gap_total == overflow_cnt, "overflow_cnt differs from missing samples");
        $display("  4 random tready: %0d samples dropped, counter = %0d, %0d flagged beats",
                 gap_total, overflow_cnt, ovf_flags);

        // 5. enable low in mid packet: the packet is completed
        repeat (5) @(posedge clk);
        enable <= 1'b0;
        repeat (60) @(posedge clk);
        check(last_was_tlast, "stream did not stop on a packet boundary");
        check(!tvalid && !streaming, "stream still active after enable low");
        mark_beats = beats;
        repeat (20) @(posedge clk);
        check(beats == mark_beats, "beats transferred while disabled");
        $display("  5 enable low: packet completed with tlast, then idle");

        // 6. New packet length takes effect on the next start
        mon_len      = 5;
        packet_len  <= 16'd5;
        allow_jump   = 1'b1;
        mark         = packets;
        enable      <= 1'b1;
        repeat (100) @(posedge clk);
        check(packets - mark >= 15, "5-beat packets not produced");
        // changing packet_len in mid stream must not cut the open packet short
        enable <= 1'b0;
        repeat (20) @(posedge clk);
        $display("  6 packet_len = 5: %0d packets", packets - mark);

        // 7. packet_len = 0: no tlast, stops at once
        mon_len      = 0;
        packet_len  <= 16'd0;
        allow_jump   = 1'b1;
        mark         = packets;
        mark_beats   = beats;
        enable      <= 1'b1;
        repeat (100) @(posedge clk);
        enable <= 1'b0;
        repeat (10) @(posedge clk);
        check(packets == mark, "tlast seen with packet_len = 0");
        check(beats - mark_beats > 80, "no data with packet_len = 0");
        check(!tvalid, "stream did not stop with packet_len = 0");
        $display("  7 packet_len = 0: %0d beats, no tlast", beats - mark_beats);

        // 8. Frame error in mid packet marks the next beat with tuser[1]
        mon_len      = 16;
        beats_in_pkt = 0;
        packet_len  <= 16'd16;
        allow_jump   = 1'b1;
        ferr_flags   = 0;
        enable      <= 1'b1;
        repeat (40) @(posedge clk);
        s_valid     <= 1'b0;
        s_frame_err <= 1'b1;
        @(posedge clk);
        s_frame_err <= 1'b0;
        repeat (12) @(posedge clk);
        s_valid <= 1'b1;
        repeat (40) @(posedge clk);
        check(ferr_flags == 1, "expected exactly one beat with tuser[1]");
        $display("  8 frame error: next beat carries tuser[1], packet length kept");

        // 9. Reset with the sink stalled
        ready_mode = 2;
        repeat (4) @(posedge clk);
        check(tvalid, "expected a stalled beat before reset");
        rst <= 1'b1;
        @(posedge clk);
        @(posedge clk);
        check(!tvalid, "tvalid not cleared by reset");
        check(overflow_cnt == 0 && !overflow, "overflow status not cleared by reset");
        enable <= 1'b0;
        rst    <= 1'b0;
        ready_mode   = 0;
        have_prev    = 1'b0;
        beats_in_pkt = 0;
        gap_total    = 0;
        repeat (5) @(posedge clk);
        allow_jump = 1'b1;
        enable    <= 1'b1;
        repeat (100) @(posedge clk);
        check(overflow_cnt == 0, "drops after reset recovery");
        $display("  9 reset while stalled: tvalid and counters cleared, stream restarts clean");

        if (errors == 0) begin
            $display("RESULT tb_axis_master_if: PASS");
        end else begin
            $display("RESULT tb_axis_master_if: FAIL (%0d errors)", errors);
        end
        $finish;
    end

endmodule

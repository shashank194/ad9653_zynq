//------------------------------------------------------------------------------
// tb_ad9653_frame_align.v                        SIMULATION ONLY - unit testbench
//
// Drives ad9653_frame_align from a behavioural "bitslip rotator": the FCO word
// is 8'hF0 rotated by an offset, and each BITSLIP pulse moves the offset by one
// position after a three-cycle latency.
//------------------------------------------------------------------------------
`timescale 1ns / 1ps

module tb_ad9653_frame_align;

    localparam integer WAIT_CYCLES = 8;
    localparam integer LOCK_CYCLES = 8;

    reg        clk = 1'b0;
    reg        rst = 1'b1;
    wire [7:0] fco_word;
    wire       bitslip;
    wire       aligned;
    wire       frame_ok;
    wire       frame_err;
    wire [7:0] slip_cnt;
    wire [2:0] state_dbg;

    always #4 clk = ~clk;

    ad9653_frame_align #(
        .FRAME_PATTERN (8'hF0),
        .WAIT_CYCLES   (WAIT_CYCLES),
        .LOCK_CYCLES   (LOCK_CYCLES)
    ) dut (
        .clk       (clk),
        .rst       (rst),
        .fco_word  (fco_word),
        .bitslip   (bitslip),
        .aligned   (aligned),
        .frame_ok  (frame_ok),
        .frame_err (frame_err),
        .slip_cnt  (slip_cnt),
        .state_dbg (state_dbg)
    );

    // Behavioural deserialiser alignment
    integer    offset     = 0;
    reg  [2:0] slip_pipe  = 3'b000;
    reg        corrupt    = 1'b0;
    wire [15:0] doubled   = {8'hF0, 8'hF0};
    wire [7:0]  rotated   = doubled >> offset;

    assign fco_word = corrupt ? 8'h3C : rotated;

    always @(posedge clk) begin
        slip_pipe <= {slip_pipe[1:0], bitslip};
        if (slip_pipe[2]) begin
            offset <= (offset + 7) % 8;
        end
    end

    // Checks on the BITSLIP pulse itself
    integer errors          = 0;
    integer since_last_slip = 1000;
    reg     bitslip_q       = 1'b0;
    integer frame_err_seen  = 0;

    always @(posedge clk) begin
        bitslip_q <= bitslip;
        if (bitslip && bitslip_q) begin
            errors = errors + 1;
            $display("ERROR %0t: BITSLIP wider than one cycle", $time);
        end
        if (bitslip) begin
            if (since_last_slip < WAIT_CYCLES) begin
                errors = errors + 1;
                $display("ERROR %0t: BITSLIP pulses only %0d cycles apart", $time, since_last_slip);
            end
            since_last_slip <= 0;
        end else begin
            since_last_slip <= since_last_slip + 1;
        end
        if (frame_err) begin
            frame_err_seen = frame_err_seen + 1;
        end
        if (frame_ok && (fco_word != 8'hF0)) begin
            errors = errors + 1;
            $display("ERROR %0t: frame_ok with word %h", $time, fco_word);
        end
    end

    task wait_lock;
        input integer max_cycles;
        integer cycles;
        begin
            cycles = 0;
            while (!aligned && (cycles < max_cycles)) begin
                @(posedge clk);
                cycles = cycles + 1;
            end
            if (!aligned) begin
                errors = errors + 1;
                $display("ERROR %0t: no lock within %0d cycles", $time, max_cycles);
            end
        end
    endtask

    integer start;
    integer expected_slips;

    initial begin
        // Test 1: every starting alignment
        for (start = 0; start < 8; start = start + 1) begin
            rst = 1'b1;
            repeat (4) @(posedge clk);
            offset = start;
            @(posedge clk);
            rst <= 1'b0;
            wait_lock(400);
            expected_slips = start;
            if (slip_cnt !== expected_slips) begin
                errors = errors + 1;
                $display("ERROR: start offset %0d used %0d slips, expected %0d",
                         start, slip_cnt, expected_slips);
            end else begin
                $display("  start offset %0d : locked after %0d BITSLIP pulses", start, slip_cnt);
            end
            repeat (20) @(posedge clk);
            if (!aligned || !frame_ok) begin
                errors = errors + 1;
                $display("ERROR: lock not held for offset %0d", start);
            end
        end

        // Test 2: a corrupted word drops lock and raises frame_err; the good
        // word returns, so the FSM must re-lock without slipping.
        expected_slips  = slip_cnt;
        frame_err_seen  = 0;
        @(posedge clk);
        corrupt <= 1'b1;
        @(posedge clk);
        corrupt <= 1'b0;
        @(posedge clk);
        @(posedge clk);
        if (aligned) begin
            errors = errors + 1;
            $display("ERROR: aligned stayed high after a bad FCO word");
        end
        wait_lock(100);
        if (frame_err_seen != 1) begin
            errors = errors + 1;
            $display("ERROR: expected 1 frame_err pulse, saw %0d", frame_err_seen);
        end
        if (slip_cnt !== expected_slips) begin
            errors = errors + 1;
            $display("ERROR: transient error caused %0d extra slips", slip_cnt - expected_slips);
        end
        $display("  transient FCO error : frame_err pulse, re-locked without BITSLIP");

        // Test 3: real loss of alignment (offset jumps by 3): frame_err, then
        // three more slips bring it back.
        frame_err_seen = 0;
        expected_slips = slip_cnt + 3;
        @(posedge clk);
        offset = (offset + 3) % 8;
        wait (!aligned);
        wait_lock(400);
        if (frame_err_seen != 1) begin
            errors = errors + 1;
            $display("ERROR: expected 1 frame_err pulse on lost alignment, saw %0d", frame_err_seen);
        end
        if (slip_cnt !== expected_slips) begin
            errors = errors + 1;
            $display("ERROR: re-alignment used %0d slips, expected 3", slip_cnt - (expected_slips - 3));
        end
        $display("  lost alignment      : frame_err pulse, re-locked after 3 BITSLIP pulses");

        // Test 4: reset clears lock and the slip counter
        @(posedge clk);
        rst <= 1'b1;
        @(posedge clk);
        @(posedge clk);
        if (aligned || (slip_cnt !== 8'd0) || bitslip) begin
            errors = errors + 1;
            $display("ERROR: reset did not clear the FSM");
        end
        rst <= 1'b0;
        wait_lock(400);

        if (errors == 0) begin
            $display("RESULT tb_ad9653_frame_align: PASS");
        end else begin
            $display("RESULT tb_ad9653_frame_align: FAIL (%0d errors)", errors);
        end
        $finish;
    end

endmodule

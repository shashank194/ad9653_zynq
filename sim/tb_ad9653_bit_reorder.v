//------------------------------------------------------------------------------
// tb_ad9653_bit_reorder.v                        SIMULATION ONLY - unit testbench
//
// Checks both lane formats of AD9653 datasheet Figure 2 against a reference
// written straight from the figure: the bit transmitted in slot k (k = 0 first)
// of each lane is listed in the tables below.
//------------------------------------------------------------------------------
`timescale 1ns / 1ps

module tb_ad9653_bit_reorder;

    reg         clk = 1'b0;
    reg         rst = 1'b1;
    reg  [31:0] d0_bytewise = 32'd0;
    reg  [31:0] d1_bytewise = 32'd0;
    reg  [31:0] d0_bitwise  = 32'd0;
    reg  [31:0] d1_bitwise  = 32'd0;
    reg         in_valid    = 1'b0;
    wire [63:0] out_bytewise;
    wire [63:0] out_bitwise;
    wire        valid_bytewise;
    wire        valid_bitwise;

    always #4 clk = ~clk;

    ad9653_bit_reorder #(.BITWISE_MODE(0)) dut_bytewise (
        .clk(clk), .rst(rst), .d0_word(d0_bytewise), .d1_word(d1_bytewise),
        .in_valid(in_valid), .samples(out_bytewise), .sample_valid(valid_bytewise)
    );

    ad9653_bit_reorder #(.BITWISE_MODE(1)) dut_bitwise (
        .clk(clk), .rst(rst), .d0_word(d0_bitwise), .d1_word(d1_bitwise),
        .in_valid(in_valid), .samples(out_bitwise), .sample_valid(valid_bitwise)
    );

    // Datasheet Figure 2: sample bit sent in slot 0..7 of each lane
    integer bytewise_d0 [0:7];
    integer bytewise_d1 [0:7];
    integer bitwise_d0  [0:7];
    integer bitwise_d1  [0:7];
    integer slot;

    initial begin
        for (slot = 0; slot < 8; slot = slot + 1) begin
            bytewise_d0[slot] = 7  - slot;        // D07 D06 ... D01 LSB
            bytewise_d1[slot] = 15 - slot;        // MSB D14 ... D08
            bitwise_d0[slot]  = 14 - 2 * slot;    // D14 D12 ... D02 LSB
            bitwise_d1[slot]  = 15 - 2 * slot;    // MSB D13 ... D01
        end
    end

    // Serialise one sample the way the ADC does; slot 0 lands in word bit 7.
    function [7:0] serialise;
        input [15:0] sample;
        input integer mode;      // 0 bytewise, 1 bitwise
        input integer lane;      // 0 D0, 1 D1
        integer k;
        integer source_bit;
        begin
            for (k = 0; k < 8; k = k + 1) begin
                if (mode == 0) begin
                    source_bit = (lane == 0) ? bytewise_d0[k] : bytewise_d1[k];
                end else begin
                    source_bit = (lane == 0) ? bitwise_d0[k] : bitwise_d1[k];
                end
                serialise[7 - k] = sample[source_bit];
            end
        end
    endfunction

    integer    errors = 0;
    integer    trial;
    integer    ch;
    reg [15:0] sample [0:3];
    reg [63:0] expected;

    task apply_and_check;
        begin
            for (ch = 0; ch < 4; ch = ch + 1) begin
                d0_bytewise[8*ch +: 8] = serialise(sample[ch], 0, 0);
                d1_bytewise[8*ch +: 8] = serialise(sample[ch], 0, 1);
                d0_bitwise[8*ch +: 8]  = serialise(sample[ch], 1, 0);
                d1_bitwise[8*ch +: 8]  = serialise(sample[ch], 1, 1);
            end
            expected = {sample[3], sample[2], sample[1], sample[0]};
            in_valid = 1'b1;
            @(posedge clk);
            #1;
            if (!valid_bytewise || (out_bytewise !== expected)) begin
                errors = errors + 1;
                $display("ERROR bytewise: got %h expected %h", out_bytewise, expected);
            end
            if (!valid_bitwise || (out_bitwise !== expected)) begin
                errors = errors + 1;
                $display("ERROR bitwise : got %h expected %h", out_bitwise, expected);
            end
        end
    endtask

    integer bit_pos;

    initial begin
        repeat (3) @(posedge clk);
        #1 rst = 1'b0;

        // Walking one through every bit of every channel
        for (ch = 0; ch < 4; ch = ch + 1) begin
            for (bit_pos = 0; bit_pos < 16; bit_pos = bit_pos + 1) begin
                sample[0] = 16'd0;
                sample[1] = 16'd0;
                sample[2] = 16'd0;
                sample[3] = 16'd0;
                sample[ch] = 16'd1 << bit_pos;
                apply_and_check;
            end
        end
        $display("  walking-one, 4 channels x 16 bits, both lane formats checked");

        // Random samples
        for (trial = 0; trial < 2000; trial = trial + 1) begin
            sample[0] = $random;
            sample[1] = $random;
            sample[2] = $random;
            sample[3] = $random;
            apply_and_check;
        end
        $display("  2000 random 4-channel samples, both lane formats checked");

        // Valid follows in_valid by one cycle; reset clears it
        in_valid = 1'b0;
        @(posedge clk);
        #1;
        if (valid_bytewise || valid_bitwise) begin
            errors = errors + 1;
            $display("ERROR: sample_valid did not follow in_valid low");
        end
        in_valid = 1'b1;
        rst      = 1'b1;
        @(posedge clk);
        #1;
        if (valid_bytewise || valid_bitwise || (out_bytewise !== 64'd0)) begin
            errors = errors + 1;
            $display("ERROR: reset did not clear the output register");
        end

        if (errors == 0) begin
            $display("RESULT tb_ad9653_bit_reorder: PASS");
        end else begin
            $display("RESULT tb_ad9653_bit_reorder: FAIL (%0d errors)", errors);
        end
        $finish;
    end

endmodule

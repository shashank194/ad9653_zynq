//------------------------------------------------------------------------------
// ad9653_model.v                                 SIMULATION ONLY - NOT SYNTHESIZABLE
//
// Behavioural model of the AD9653 serial LVDS outputs in two-lane, 1x frame,
// 16-bit DDR mode (datasheet Figure 2).
//
//   * one sample = 8 bit periods on each lane, MSB first
//   * FCO is high for the first four bit periods of a sample, low for the rest
//   * DCO toggles in the middle of every bit (tDATA = tSAMPLE/16), rising in
//     the middle of the first bit: DCO = 4 x fs, both edges capture data
//   * BITWISE_MODE = 0 : bytewise, D1 = D15..D8,           D0 = D7..D0
//     BITWISE_MODE = 1 : bitwise,  D1 = D15,D13,...,D1,    D0 = D14,D12,...,D0
//
// Channel test data (sample index n):
//   A : incrementing count          n
//   B : sawtooth ramp               0x8000 + 64 n
//   C : alternating bit pattern     0xAAAA, 0x5555, 0xAAAA, ...
//   D : sine wave, twos complement  29491 sin(2 pi n / SINE_PERIOD)
//
// Not modelled: analogue inputs, the 16-sample pipeline latency, LVDS levels.
//------------------------------------------------------------------------------
`timescale 1ns / 1ps

module ad9653_model #(
    parameter real    T_SAMPLE_NS    = 8.0,     // 1 / fs
    parameter integer BITWISE_MODE   = 0,
    parameter real    START_DELAY_NS = 50.0,    // outputs start this long after power-up
    parameter integer SINE_PERIOD    = 64,
    parameter real    T_LD_NS        = 0.0      // D1 lane delay against D0 (typ 0.09)
) (
    input  wire       pdwn,                     // 1 = power-down, outputs static
    output wire       dco_p,
    output wire       dco_n,
    output wire       fco_p,
    output wire       fco_n,
    output wire [3:0] d0_p,                     // [0]=A [1]=B [2]=C [3]=D
    output wire [3:0] d0_n,
    output wire [3:0] d1_p,
    output wire [3:0] d1_n
);

    reg        dco = 1'b0;
    reg        fco = 1'b0;
    reg  [3:0] d0  = 4'b0000;
    reg  [3:0] d1  = 4'b0000;
    wire [3:0] d1_dly;

    assign #(T_LD_NS) d1_dly = d1;

    assign dco_p = dco;
    assign dco_n = ~dco;
    assign fco_p = fco;
    assign fco_n = ~fco;
    assign d0_p  = d0;
    assign d0_n  = ~d0;
    assign d1_p  = d1_dly;
    assign d1_n  = ~d1_dly;

    // Visible to the testbench scoreboard
    integer    sample_idx = 0;          // index of the sample being sent
    reg [63:0] sample_bus = 64'd0;      // {D, C, B, A} being sent
    reg        slip_req   = 1'b0;       // set by the testbench: stretch one frame by a bit
    event      sample_start;

    function [15:0] pattern;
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
                    angle = 6.283185307179586 * (n % SINE_PERIOD) / SINE_PERIOD;
                    value = $rtoi(29491.0 * $sin(angle));
                end
            endcase
            pattern = value[15:0];
        end
    endfunction

    function [7:0] lane_word;
        input [15:0] sample;
        input integer lane;             // 0 = D0, 1 = D1
        begin
            if (BITWISE_MODE != 0) begin
                if (lane == 1) begin
                    lane_word = {sample[15], sample[13], sample[11], sample[9],
                                 sample[7],  sample[5],  sample[3],  sample[1]};
                end else begin
                    lane_word = {sample[14], sample[12], sample[10], sample[8],
                                 sample[6],  sample[4],  sample[2],  sample[0]};
                end
            end else begin
                lane_word = (lane == 1) ? sample[15:8] : sample[7:0];
            end
        end
    endfunction

    real       half_bit_ns;
    integer    slot;
    integer    ch;
    reg [15:0] sample [0:3];
    reg [7:0]  word0  [0:3];
    reg [7:0]  word1  [0:3];

    initial begin
        half_bit_ns = T_SAMPLE_NS / 16.0;
        #(START_DELAY_NS);
        forever begin
            if (pdwn) begin
                dco = 1'b0;
                fco = 1'b0;
                d0  = 4'b0000;
                d1  = 4'b0000;
                wait (!pdwn);
                #(START_DELAY_NS);
            end

            for (ch = 0; ch < 4; ch = ch + 1) begin
                sample[ch] = pattern(ch, sample_idx);
                word0[ch]  = lane_word(sample[ch], 0);
                word1[ch]  = lane_word(sample[ch], 1);
            end
            sample_bus = {sample[3], sample[2], sample[1], sample[0]};
            -> sample_start;

            for (slot = 0; slot < 8; slot = slot + 1) begin
                fco = (slot < 4);
                for (ch = 0; ch < 4; ch = ch + 1) begin
                    d0[ch] = word0[ch][7 - slot];
                    d1[ch] = word1[ch][7 - slot];
                end
                #(half_bit_ns) dco = ~dco;
                #(half_bit_ns);
            end
            sample_idx = sample_idx + 1;

            // Fault injection: one extra bit period moves the frame boundary
            // by one bit against the receiver's divided clock.
            if (slip_req) begin
                #(half_bit_ns) dco = ~dco;
                #(half_bit_ns);
                slip_req = 1'b0;
            end
        end
    end

endmodule

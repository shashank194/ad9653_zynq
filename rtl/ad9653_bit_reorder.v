//------------------------------------------------------------------------------
// ad9653_bit_reorder.v                                   SYNTHESIZABLE HARDWARE
//
// Rebuilds the four 16-bit samples from the two serial lanes of each channel.
// Every lane word arrives with the first received bit in [7] (MSB first, the
// AD9653 default).  AD9653 datasheet Figure 2, two-lane, 1x frame, 16 bit:
//
//   BITWISE_MODE = 0  bytewise, register 0x21 = 0x30 (power-on default)
//       D1 lane : D15 D14 D13 D12 D11 D10 D09 D08
//       D0 lane : D07 D06 D05 D04 D03 D02 D01 D00
//       sample  = {d1[7:0], d0[7:0]}
//
//   BITWISE_MODE = 1  bitwise, register 0x21 = 0x20 (written over SPI)
//       D1 lane : D15 D13 D11 D09 D07 D05 D03 D01
//       D0 lane : D14 D12 D10 D08 D06 D04 D02 D00
//       sample  = {d1[7],d0[7], d1[6],d0[6], ... , d1[0],d0[0]}
//
// Lane words are packed {channel D, C, B, A}, eight bits each; the output is
// samples = {CH-D, CH-C, CH-B, CH-A}, sixteen bits each.  One register stage.
//------------------------------------------------------------------------------
`timescale 1ns / 1ps

module ad9653_bit_reorder #(
    parameter integer BITWISE_MODE = 0
) (
    input  wire        clk,
    input  wire        rst,           // synchronous, active high
    input  wire [31:0] d0_word,       // D0 lanes {D, C, B, A}
    input  wire [31:0] d1_word,       // D1 lanes {D, C, B, A}
    input  wire        in_valid,      // words are frame aligned

    output reg  [63:0] samples,       // {CH-D, CH-C, CH-B, CH-A}
    output reg         sample_valid
);

    wire [63:0] merged;

    genvar ch;
    genvar bit_idx;
    generate
        for (ch = 0; ch < 4; ch = ch + 1) begin : g_channel
            wire [7:0] d0 = d0_word[8*ch +: 8];
            wire [7:0] d1 = d1_word[8*ch +: 8];

            if (BITWISE_MODE != 0) begin : g_bitwise
                for (bit_idx = 0; bit_idx < 8; bit_idx = bit_idx + 1) begin : g_bit
                    assign merged[16*ch + 2*bit_idx]     = d0[bit_idx];
                    assign merged[16*ch + 2*bit_idx + 1] = d1[bit_idx];
                end
            end else begin : g_bytewise
                assign merged[16*ch +: 16] = {d1, d0};
            end
        end
    endgenerate

    always @(posedge clk) begin
        if (rst) begin
            samples      <= 64'd0;
            sample_valid <= 1'b0;
        end else begin
            samples      <= merged;
            sample_valid <= in_valid;
        end
    end

endmodule

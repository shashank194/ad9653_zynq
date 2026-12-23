//------------------------------------------------------------------------------
// ad9653_frame_align.v                                   SYNTHESIZABLE HARDWARE
//
// Frame alignment FSM for the AD9653 serial LVDS interface.
//
// The FCO lane is deserialised 1:8 exactly like the data lanes.  In 1x frame
// mode the AD9653 drives FCO high for the first four bits of every sample and
// low for the last four (datasheet Figure 2), so a correctly aligned FCO word,
// first received bit in the MSB, reads 8'b1111_0000 = 8'hF0.
//
// The FSM pulses BITSLIP (one adc_clk cycle, common to FCO and all eight data
// ISERDES) until the FCO word matches, then reports "aligned".
//
//   RESET  -> WAIT   : after the ISERDES reset is released
//   WAIT   -> CHECK  : WAIT_CYCLES adc_clk cycles (ISERDES BITSLIP latency)
//   CHECK  -> LOCKED : LOCK_CYCLES consecutive words == FRAME_PATTERN
//   CHECK  -> SLIP   : word != FRAME_PATTERN
//   SLIP   -> WAIT   : one BITSLIP pulse on all lanes
//   LOCKED -> CHECK  : word != FRAME_PATTERN (frame_err pulse)
//------------------------------------------------------------------------------
`timescale 1ns / 1ps

module ad9653_frame_align #(
    parameter [7:0]   FRAME_PATTERN = 8'hF0,
    parameter integer WAIT_CYCLES   = 8,    // 2..255, must cover BITSLIP latency
    parameter integer LOCK_CYCLES   = 8     // 1..255, good words before LOCKED
) (
    input  wire       clk,        // adc_clk (ISERDES CLKDIV)
    input  wire       rst,        // synchronous, active high
    input  wire [7:0] fco_word,   // deserialised FCO lane, first bit in [7]

    output reg        bitslip,    // 1-cycle pulse to every ISERDES
    output reg        aligned,    // registered: FSM is in LOCKED
    output wire       frame_ok,   // LOCKED and the current word matches
    output reg        frame_err,  // 1-cycle pulse: lock was lost
    output reg  [7:0] slip_cnt,   // BITSLIP pulses since reset (saturating)
    output wire [2:0] state_dbg
);

    localparam [2:0] ST_RESET  = 3'd0;
    localparam [2:0] ST_WAIT   = 3'd1;
    localparam [2:0] ST_CHECK  = 3'd2;
    localparam [2:0] ST_SLIP   = 3'd3;
    localparam [2:0] ST_LOCKED = 3'd4;

    reg [2:0] state;
    reg [7:0] wait_cnt;
    reg [7:0] lock_cnt;

    wire match = (fco_word == FRAME_PATTERN);

    assign frame_ok  = (state == ST_LOCKED) && match;
    assign state_dbg = state;

    always @(posedge clk) begin
        if (rst) begin
            state     <= ST_RESET;
            bitslip   <= 1'b0;
            aligned   <= 1'b0;
            frame_err <= 1'b0;
            slip_cnt  <= 8'd0;
            wait_cnt  <= 8'd0;
            lock_cnt  <= 8'd0;
        end else begin
            bitslip   <= 1'b0;
            frame_err <= 1'b0;

            case (state)
                ST_RESET: begin
                    aligned  <= 1'b0;
                    wait_cnt <= 8'd0;
                    state    <= ST_WAIT;
                end

                ST_WAIT: begin
                    if (wait_cnt == WAIT_CYCLES - 1) begin
                        lock_cnt <= 8'd0;
                        state    <= ST_CHECK;
                    end else begin
                        wait_cnt <= wait_cnt + 8'd1;
                    end
                end

                ST_CHECK: begin
                    if (match) begin
                        if (lock_cnt == LOCK_CYCLES - 1) begin
                            aligned <= 1'b1;
                            state   <= ST_LOCKED;
                        end else begin
                            lock_cnt <= lock_cnt + 8'd1;
                        end
                    end else begin
                        state <= ST_SLIP;
                    end
                end

                ST_SLIP: begin
                    bitslip  <= 1'b1;
                    wait_cnt <= 8'd0;
                    state    <= ST_WAIT;
                    if (slip_cnt != 8'hFF) begin
                        slip_cnt <= slip_cnt + 8'd1;
                    end
                end

                ST_LOCKED: begin
                    if (!match) begin
                        aligned   <= 1'b0;
                        frame_err <= 1'b1;
                        lock_cnt  <= 8'd0;
                        state     <= ST_CHECK;
                    end
                end

                default: begin
                    state <= ST_RESET;
                end
            endcase
        end
    end

endmodule

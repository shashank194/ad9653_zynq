//------------------------------------------------------------------------------
// ad9653_status_sync.v                                   SYNTHESIZABLE HARDWARE
//
// Carries the adc_clk domain status of ad9653_axis_master into the system
// clock domain.  "aligned" uses a two-flop synchroniser; the counters travel
// together through a request/acknowledge handshake, so the system side always
// reads a consistent snapshot.
//------------------------------------------------------------------------------
`timescale 1ns / 1ps

module ad9653_status_sync (
    // adc_clk domain
    input  wire        adc_clk,
    input  wire        adc_aresetn,      // active low (ad9653_axis_master.adc_aresetn)
    input  wire        aligned,
    input  wire        frame_err,        // 1-cycle pulse
    input  wire [7:0]  slip_cnt,
    input  wire [31:0] overflow_cnt,
    input  wire        dco_lost,         // reference clock domain

    // system clock domain
    input  wire        sys_clk,
    output wire        aligned_sys,
    output wire        dco_lost_sys,
    output reg  [15:0] frame_err_cnt_sys = 16'd0,
    output reg  [7:0]  slip_cnt_sys      = 8'd0,
    output reg  [31:0] overflow_cnt_sys  = 32'd0
);

    wire adc_rst = ~adc_aresetn;

    // Frame errors are pulses: count them where they happen.
    reg [15:0] frame_err_cnt = 16'd0;

    always @(posedge adc_clk) begin
        if (adc_rst) begin
            frame_err_cnt <= 16'd0;
        end else if (frame_err && (frame_err_cnt != 16'hFFFF)) begin
            frame_err_cnt <= frame_err_cnt + 16'd1;
        end
    end

    // Snapshot register and request toggle (adc_clk)
    reg  [55:0] snap_hold = 56'd0;
    reg         req       = 1'b0;
    reg         ack       = 1'b0;

    (* ASYNC_REG = "TRUE" *) reg [1:0] ack_sync = 2'b00;
    (* ASYNC_REG = "TRUE" *) reg [1:0] req_sync = 2'b00;
    (* ASYNC_REG = "TRUE" *) reg [1:0] aligned_sync = 2'b00;
    (* ASYNC_REG = "TRUE" *) reg [1:0] lost_sync    = 2'b11;

    always @(posedge adc_clk) begin
        ack_sync <= {ack_sync[0], ack};
        if (ack_sync[1] == req) begin
            snap_hold <= {frame_err_cnt, slip_cnt, overflow_cnt};
            req       <= ~req;
        end
    end

    // Capture (sys_clk): snap_hold has been stable for two sys_clk cycles
    always @(posedge sys_clk) begin
        req_sync     <= {req_sync[0], req};
        aligned_sync <= {aligned_sync[0], aligned};
        lost_sync    <= {lost_sync[0], dco_lost};
        if (req_sync[1] != ack) begin
            {frame_err_cnt_sys, slip_cnt_sys, overflow_cnt_sys} <= snap_hold;
            ack <= req_sync[1];
        end
    end

    assign aligned_sys  = aligned_sync[1];
    assign dco_lost_sys = lost_sync[1];

endmodule

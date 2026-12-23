//------------------------------------------------------------------------------
// ad9653_axis_master.v                                   SYNTHESIZABLE HARDWARE
//
// AD9653 quad 16-bit ADC (two-lane, 1x frame, 16-bit DDR) to AXI4-Stream.
//
//   ad9653_lvds_rx     IBUFDS, IDELAYE2, ISERDESE2 1:8 DDR, BUFIO/BUFR clocking
//   ad9653_frame_align FCO word check against 8'hF0, BITSLIP FSM
//   ad9653_bit_reorder two lane words -> 16-bit sample, four channels
//   axis_master_if     64-bit AXI4-Stream master, skid buffer, overflow count
//
// m_axis_tdata = {CH-D, CH-C, CH-B, CH-A}; one beat per adc_clk cycle.
// The AXI4-Stream interface and all status outputs are synchronous to adc_clk.
//
// enable may come from any clock domain (it is synchronised here).  packet_len
// is sampled only at the first beat of a packet: change it while enable is low.
//
// frame_err pulses whenever alignment is lost: a wrong FCO word, or the DCO
// stopping (dco_lost).  The receiver then re-aligns by itself and the first
// beat after the gap carries tuser[1]; the AXI4-Stream side is not reset.
//------------------------------------------------------------------------------
`timescale 1ns / 1ps

module ad9653_axis_master #(
    parameter integer BITWISE_MODE = 0,                // 0: reg 0x21 = 0x30, 1: 0x20
    parameter integer IDELAY_INIT  = 0,
    parameter [8:0]   LANE_INVERT  = 9'b0_0000_0000,
    parameter         IODELAY_GRP  = "ad9653_iodelay",
    parameter         DIFF_TERM    = "TRUE",
    parameter         IOSTANDARD   = "LVDS_25"
) (
    // AD9653 LVDS interface
    input  wire        dco_p,
    input  wire        dco_n,
    input  wire        fco_p,
    input  wire        fco_n,
    input  wire [3:0]  d0_p,
    input  wire [3:0]  d0_n,
    input  wire [3:0]  d1_p,
    input  wire [3:0]  d1_n,

    input  wire        ref_clk_200,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 rst RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_HIGH" *)
    input  wire        rst,

    // Control
    input  wire        enable,
    input  wire [15:0] packet_len,

    // IDELAY tap control (dly_clk domain)
    input  wire        dly_clk,
    input  wire [8:0]  dly_ld,
    input  wire [4:0]  dly_tap,
    output wire [44:0] dly_tap_rb,

    // ADC clock domain
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 adc_clk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF m_axis, ASSOCIATED_RESET adc_aresetn, FREQ_HZ 125000000" *)
    output wire        adc_clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 adc_aresetn RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    output wire        adc_aresetn,

    // AXI4-Stream master (adc_clk)
    output wire [63:0] m_axis_tdata,
    output wire        m_axis_tvalid,
    input  wire        m_axis_tready,
    output wire        m_axis_tlast,
    output wire [7:0]  m_axis_tkeep,
    output wire [1:0]  m_axis_tuser,

    // Status (adc_clk)
    output wire        aligned,
    output wire        frame_err,      // 1-cycle pulse: alignment lost
    output wire        dco_lost,       // ref_clk_200 domain: DCO not toggling
    output wire        overflow,       // sticky
    output wire [31:0] overflow_cnt,
    output wire [7:0]  slip_cnt,
    output wire        streaming,
    output wire        idelay_rdy
);

    wire        adc_rst;
    wire        rx_rst;
    wire        fsm_aligned;
    wire        bitslip;
    wire [7:0]  fco_word;
    wire [31:0] d0_word;
    wire [31:0] d1_word;
    wire        frame_ok;
    wire [63:0] samples;
    wire        sample_valid;

    assign adc_aresetn = ~adc_rst;

    ad9653_lvds_rx #(
        .IDELAY_INIT (IDELAY_INIT),
        .LANE_INVERT (LANE_INVERT),
        .IODELAY_GRP (IODELAY_GRP),
        .DIFF_TERM   (DIFF_TERM),
        .IOSTANDARD  (IOSTANDARD)
    ) u_lvds_rx (
        .dco_p       (dco_p),
        .dco_n       (dco_n),
        .fco_p       (fco_p),
        .fco_n       (fco_n),
        .d0_p        (d0_p),
        .d0_n        (d0_n),
        .d1_p        (d1_p),
        .d1_n        (d1_n),
        .ref_clk_200 (ref_clk_200),
        .rst         (rst),
        .dly_clk     (dly_clk),
        .dly_ld      (dly_ld),
        .dly_tap     (dly_tap),
        .dly_tap_rb  (dly_tap_rb),
        .adc_clk     (adc_clk),
        .adc_rst     (adc_rst),
        .rx_rst      (rx_rst),
        .dco_lost    (dco_lost),
        .bitslip     (bitslip),
        .fco_word    (fco_word),
        .d0_word     (d0_word),
        .d1_word     (d1_word),
        .idelay_rdy  (idelay_rdy)
    );

    ad9653_frame_align #(
        .FRAME_PATTERN (8'hF0),
        .WAIT_CYCLES   (8),
        .LOCK_CYCLES   (8)
    ) u_frame_align (
        .clk       (adc_clk),
        .rst       (rx_rst),
        .fco_word  (fco_word),
        .bitslip   (bitslip),
        .aligned   (fsm_aligned),
        .frame_ok  (frame_ok),
        .frame_err (),
        .slip_cnt  (slip_cnt),
        .state_dbg ()
    );

    // rx_rst is set asynchronously when the DCO stops; it clears this flop
    // directly, so "aligned" drops even while adc_clk is not running and stays
    // a clean flip-flop output for the status synchroniser.
    reg aligned_ff = 1'b0;

    always @(posedge adc_clk or posedge rx_rst) begin
        if (rx_rst) begin
            aligned_ff <= 1'b0;
        end else begin
            aligned_ff <= fsm_aligned;
        end
    end

    assign aligned = aligned_ff;

    // Any loss of alignment, by a wrong FCO word or by a receiver reset
    reg aligned_q = 1'b0;

    always @(posedge adc_clk) begin
        if (adc_rst) begin
            aligned_q <= 1'b0;
        end else begin
            aligned_q <= aligned;
        end
    end

    assign frame_err = aligned_q & ~aligned;

    ad9653_bit_reorder #(
        .BITWISE_MODE (BITWISE_MODE)
    ) u_bit_reorder (
        .clk          (adc_clk),
        .rst          (rx_rst),
        .d0_word      (d0_word),
        .d1_word      (d1_word),
        .in_valid     (frame_ok),
        .samples      (samples),
        .sample_valid (sample_valid)
    );

    // enable can be asynchronous to adc_clk
    (* ASYNC_REG = "TRUE" *) reg [1:0] enable_sync = 2'b00;

    always @(posedge adc_clk) begin
        if (adc_rst) begin
            enable_sync <= 2'b00;
        end else begin
            enable_sync <= {enable_sync[0], enable};
        end
    end

    // packet_len is quasi-static: it is copied into the adc_clk domain only
    // while the stream is disabled, so it must be written before enable.
    reg [15:0] packet_len_q = 16'd0;

    always @(posedge adc_clk) begin
        if (!enable_sync[1]) begin
            packet_len_q <= packet_len;
        end
    end

    axis_master_if u_axis_master_if (
        .clk           (adc_clk),
        .rst           (adc_rst),
        .enable        (enable_sync[1]),
        .packet_len    (packet_len_q),
        .s_data        (samples),
        .s_valid       (sample_valid & ~rx_rst),   // nothing stale after a DCO stop
        .s_frame_err   (frame_err),
        .m_axis_tdata  (m_axis_tdata),
        .m_axis_tvalid (m_axis_tvalid),
        .m_axis_tready (m_axis_tready),
        .m_axis_tlast  (m_axis_tlast),
        .m_axis_tkeep  (m_axis_tkeep),
        .m_axis_tuser  (m_axis_tuser),
        .streaming     (streaming),
        .overflow      (overflow),
        .overflow_cnt  (overflow_cnt)
    );

endmodule

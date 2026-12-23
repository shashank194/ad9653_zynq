//------------------------------------------------------------------------------
// ad9653_lvds_rx.v                                       SYNTHESIZABLE HARDWARE
//                                             (AMD/Xilinx 7-series primitives)
//
// LVDS receiver for the AD9653: DCO clocking, input delays and 1:8 DDR
// deserialisation of the FCO lane and the eight data lanes.
//
//   DCO+/-  -> IBUFDS -+-> BUFIO          -> clk_ser  (4 x fs, I/O clock)
//                      +-> BUFR (divide 4) -> adc_clk  (fs, regional clock)
//   FCO+/-  -> IBUFDS -> IDELAYE2 -> ISERDESE2 (1:8 DDR) -> fco_word[7:0]
//   D0x+/-  -> IBUFDS -> IDELAYE2 -> ISERDESE2 (1:8 DDR) -> d0_word[8*x +: 8]
//   D1x+/-  -> IBUFDS -> IDELAYE2 -> ISERDESE2 (1:8 DDR) -> d1_word[8*x +: 8]
//
// 7-series resource rules this module relies on:
//   * BUFIO drives only ISERDES/IDELAY clock pins of ONE I/O bank; BUFR drives
//     only the clock region of that bank.  DCO must enter on a clock-capable
//     pin pair (MRCC/SRCC) of the SAME bank as FCO and all data lanes.
//   * BUFIO and BUFR are driven by the same IBUFDS, so CLK and CLKDIV of every
//     ISERDESE2 are phase aligned, as the primitive requires.
//   * One IDELAYCTRL per bank with IDELAYE2s, same IODELAY_GROUP.
//
// Two resets come out of this module, both synchronous to adc_clk:
//   adc_rst : follows rst and IDELAYCTRL ready; for the AXI4-Stream logic
//   rx_rst  : adc_rst, or the DCO stopped; for ISERDES, alignment, reorder
// A DCO monitor in the reference clock domain raises dco_lost when adc_clk has
// not toggled for 32 reference clock cycles (160 ns), so an ADC power-down or
// clock interruption always ends in a fresh frame alignment.
//
// Word bit order: the first bit received is placed in bit [7] of each word
// (ISERDESE2 Q8 holds the oldest bit, Q1 the newest).
//
// Lane index for dly_ld / dly_tap_rb / LANE_INVERT:
//   0..3 = D0 lane of channel A..D, 4..7 = D1 lane of channel A..D, 8 = FCO
//------------------------------------------------------------------------------
`timescale 1ns / 1ps

module ad9653_lvds_rx #(
    parameter integer IDELAY_INIT  = 0,                // 0..31, tap loaded after reset
    parameter [8:0]   LANE_INVERT  = 9'b0_0000_0000,   // 1 = P/N swapped on the PCB
    parameter         IODELAY_GRP  = "ad9653_iodelay",
    parameter         DIFF_TERM    = "TRUE",           // internal 100 ohm, VCCO = 2.5 V only
    parameter         IOSTANDARD   = "LVDS_25",
    parameter real    REFCLK_MHZ   = 200.0
) (
    // AD9653 LVDS outputs
    input  wire        dco_p,
    input  wire        dco_n,
    input  wire        fco_p,
    input  wire        fco_n,
    input  wire [3:0]  d0_p,          // [0]=A [1]=B [2]=C [3]=D
    input  wire [3:0]  d0_n,
    input  wire [3:0]  d1_p,
    input  wire [3:0]  d1_n,

    input  wire        ref_clk_200,   // IDELAYCTRL reference clock (200 MHz)
    input  wire        rst,           // asynchronous, active high

    // IDELAY tap control, synchronous to dly_clk
    input  wire        dly_clk,
    input  wire [8:0]  dly_ld,        // load dly_tap into the selected lane(s)
    input  wire [4:0]  dly_tap,
    output wire [44:0] dly_tap_rb,    // current tap of each lane, 5 bits each

    // Divided clock domain
    output wire        adc_clk,       // fs
    output wire        adc_rst,       // synchronous to adc_clk, active high
    output wire        rx_rst,        // adc_rst, or DCO lost
    output reg         dco_lost = 1'b1, // ref_clk_200 domain: DCO is not toggling
    input  wire        bitslip,       // 1 adc_clk cycle, applied to all lanes
    output reg  [7:0]  fco_word,
    output reg  [31:0] d0_word,       // {D, C, B, A}
    output reg  [31:0] d1_word,       // {D, C, B, A}
    output wire        idelay_rdy
);

    //--------------------------------------------------------------------------
    // Reset sequencing.  rst -> IDELAYCTRL reset (stretched in the reference
    // clock domain) -> wait for IDELAYCTRL RDY -> release the adc_clk domain
    // resets synchronously.  The BUFR is never cleared: adc_clk runs whenever
    // DCO runs, so the resets always reach the adc_clk domain and the FIFO.
    //--------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg [1:0] ref_rst_sync = 2'b11;
    reg [4:0] ref_rst_cnt = 5'd0;
    reg       ref_rst     = 1'b1;

    always @(posedge ref_clk_200 or posedge rst) begin
        if (rst) begin
            ref_rst_sync <= 2'b11;
        end else begin
            ref_rst_sync <= {ref_rst_sync[0], 1'b0};
        end
    end

    // 32 reference clock cycles = 160 ns, above the IDELAYCTRL minimum pulse.
    always @(posedge ref_clk_200) begin
        if (ref_rst_sync[1]) begin
            ref_rst_cnt <= 5'd0;
            ref_rst     <= 1'b1;
        end else if (ref_rst_cnt != 5'd31) begin
            ref_rst_cnt <= ref_rst_cnt + 5'd1;
        end else begin
            ref_rst <= 1'b0;
        end
    end

    (* IODELAY_GROUP = IODELAY_GRP *)
    IDELAYCTRL u_idelayctrl (
        .RDY    (idelay_rdy),
        .REFCLK (ref_clk_200),
        .RST    (ref_rst)
    );

    //--------------------------------------------------------------------------
    // DCO clocking
    //--------------------------------------------------------------------------
    wire dco_ibuf;
    wire clk_ser;

    IBUFDS #(
        .DIFF_TERM    (DIFF_TERM),
        .IBUF_LOW_PWR ("FALSE"),
        .IOSTANDARD   (IOSTANDARD)
    ) u_ibufds_dco (
        .I  (dco_p),
        .IB (dco_n),
        .O  (dco_ibuf)
    );

    BUFIO u_bufio_dco (
        .I (dco_ibuf),
        .O (clk_ser)
    );

    BUFR #(
        .BUFR_DIVIDE ("4"),
        .SIM_DEVICE  ("7SERIES")
    ) u_bufr_dco (
        .I   (dco_ibuf),
        .CE  (1'b1),
        .CLR (1'b0),
        .O   (adc_clk)
    );

    //--------------------------------------------------------------------------
    // DCO activity monitor (reference clock domain)
    //--------------------------------------------------------------------------
    reg adc_toggle = 1'b0;

    always @(posedge adc_clk) begin
        adc_toggle <= ~adc_toggle;
    end

    (* ASYNC_REG = "TRUE" *) reg [2:0] toggle_sync = 3'b000;
    reg [4:0] quiet_cnt = 5'd0;

    always @(posedge ref_clk_200) begin
        toggle_sync <= {toggle_sync[1:0], adc_toggle};
        if (ref_rst) begin
            quiet_cnt <= 5'd0;
            dco_lost  <= 1'b1;
        end else if (toggle_sync[2] ^ toggle_sync[1]) begin
            quiet_cnt <= 5'd0;
            dco_lost  <= 1'b0;
        end else if (quiet_cnt == 5'd31) begin
            dco_lost  <= 1'b1;
        end else begin
            quiet_cnt <= quiet_cnt + 5'd1;
        end
    end

    //--------------------------------------------------------------------------
    // Asynchronous reset sources for the adc_clk domain.  They are registered
    // in the reference clock domain so that the preset/clear pins are driven
    // by flip-flops, never by combinational logic that could glitch.
    //--------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg [1:0] rdy_ref_sync = 2'b00;
    reg adc_arst = 1'b1;
    reg rx_arst  = 1'b1;

    always @(posedge ref_clk_200) begin
        rdy_ref_sync <= {rdy_ref_sync[0], idelay_rdy};
        adc_arst     <= ref_rst | ~rdy_ref_sync[1];
        rx_arst      <= ref_rst | ~rdy_ref_sync[1] | dco_lost;
    end

    //--------------------------------------------------------------------------
    // adc_clk domain resets: asserted asynchronously, released synchronously
    // 32 adc_clk cycles after the clock is running and IDELAYCTRL is ready.
    //--------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg [1:0] adc_rst_sync = 2'b11;
    reg [4:0] adc_rst_cnt = 5'd0;
    reg       adc_rst_r   = 1'b1;

    always @(posedge adc_clk or posedge adc_arst) begin
        if (adc_arst) begin
            adc_rst_sync <= 2'b11;
        end else begin
            adc_rst_sync <= {adc_rst_sync[0], 1'b0};
        end
    end

    always @(posedge adc_clk or posedge adc_arst) begin
        if (adc_arst) begin
            adc_rst_cnt <= 5'd0;
            adc_rst_r   <= 1'b1;
        end else if (adc_rst_sync[1]) begin
            adc_rst_cnt <= 5'd0;
            adc_rst_r   <= 1'b1;
        end else if (adc_rst_cnt != 5'd31) begin
            adc_rst_cnt <= adc_rst_cnt + 5'd1;
        end else begin
            adc_rst_r <= 1'b0;
        end
    end

    assign adc_rst = adc_rst_r;

    // Receiver reset: the same, plus loss of DCO (rx_arst)
    (* ASYNC_REG = "TRUE" *) reg [1:0] rx_rst_sync = 2'b11;
    reg [4:0] rx_rst_cnt = 5'd0;
    reg       rx_rst_r   = 1'b1;

    always @(posedge adc_clk or posedge rx_arst) begin
        if (rx_arst) begin
            rx_rst_sync <= 2'b11;
        end else begin
            rx_rst_sync <= {rx_rst_sync[0], 1'b0};
        end
    end

    always @(posedge adc_clk or posedge rx_arst) begin
        if (rx_arst) begin
            rx_rst_cnt <= 5'd0;
            rx_rst_r   <= 1'b1;
        end else if (rx_rst_sync[1]) begin
            rx_rst_cnt <= 5'd0;
            rx_rst_r   <= 1'b1;
        end else if (rx_rst_cnt != 5'd31) begin
            rx_rst_cnt <= rx_rst_cnt + 5'd1;
        end else begin
            rx_rst_r <= 1'b0;
        end
    end

    assign rx_rst = rx_rst_r;

    //--------------------------------------------------------------------------
    // IDELAY tap loading.  IDELAYE2 in VAR_LOAD mode powers up at tap 0, so
    // IDELAY_INIT is loaded into every lane once IDELAYCTRL reports ready.
    //--------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg [1:0] rdy_sync = 2'b00;
    reg rdy_seen  = 1'b0;
    reg auto_load = 1'b0;

    always @(posedge dly_clk) begin
        rdy_sync  <= {rdy_sync[0], idelay_rdy};
        rdy_seen  <= rdy_sync[1];
        auto_load <= rdy_sync[1] & ~rdy_seen;
    end

    wire [4:0] tap_in  = auto_load ? IDELAY_INIT[4:0] : dly_tap;
    wire [8:0] tap_ld  = dly_ld | {9{auto_load}};

    //--------------------------------------------------------------------------
    // Nine identical lanes: IBUFDS -> IDELAYE2 -> ISERDESE2 (1:8, DDR)
    //--------------------------------------------------------------------------
    wire [8:0]  lane_p = {fco_p, d1_p, d0_p};
    wire [8:0]  lane_n = {fco_n, d1_n, d0_n};
    wire [71:0] lane_q;

    genvar lane;
    generate
        for (lane = 0; lane < 9; lane = lane + 1) begin : g_lane
            wire       pad_data;
            wire       dly_data;
            wire [7:0] q;

            IBUFDS #(
                .DIFF_TERM    (DIFF_TERM),
                .IBUF_LOW_PWR ("FALSE"),
                .IOSTANDARD   (IOSTANDARD)
            ) u_ibufds (
                .I  (lane_p[lane]),
                .IB (lane_n[lane]),
                .O  (pad_data)
            );

            (* IODELAY_GROUP = IODELAY_GRP *)
            IDELAYE2 #(
                .CINVCTRL_SEL          ("FALSE"),
                .DELAY_SRC             ("IDATAIN"),
                .HIGH_PERFORMANCE_MODE ("TRUE"),
                .IDELAY_TYPE           ("VAR_LOAD"),
                .IDELAY_VALUE          (0),
                .PIPE_SEL              ("FALSE"),
                .REFCLK_FREQUENCY      (REFCLK_MHZ),
                .SIGNAL_PATTERN        ("DATA")
            ) u_idelay (
                .CNTVALUEOUT (dly_tap_rb[5*lane +: 5]),
                .DATAOUT     (dly_data),
                .C           (dly_clk),
                .CE          (1'b0),
                .CINVCTRL    (1'b0),
                .CNTVALUEIN  (tap_in),
                .DATAIN      (1'b0),
                .IDATAIN     (pad_data),
                .INC         (1'b0),
                .LD          (tap_ld[lane]),
                .LDPIPEEN    (1'b0),
                .REGRST      (1'b0)
            );

            ISERDESE2 #(
                .DATA_RATE         ("DDR"),
                .DATA_WIDTH        (8),
                .DYN_CLKDIV_INV_EN ("FALSE"),
                .DYN_CLK_INV_EN    ("FALSE"),
                .INIT_Q1           (1'b0),
                .INIT_Q2           (1'b0),
                .INIT_Q3           (1'b0),
                .INIT_Q4           (1'b0),
                .INTERFACE_TYPE    ("NETWORKING"),
                .IOBDELAY          ("IFD"),
                .NUM_CE            (2),
                .OFB_USED          ("FALSE"),
                .SERDES_MODE       ("MASTER"),
                .SRVAL_Q1          (1'b0),
                .SRVAL_Q2          (1'b0),
                .SRVAL_Q3          (1'b0),
                .SRVAL_Q4          (1'b0)
            ) u_iserdes (
                .O            (),
                .Q1           (q[0]),     // newest bit
                .Q2           (q[1]),
                .Q3           (q[2]),
                .Q4           (q[3]),
                .Q5           (q[4]),
                .Q6           (q[5]),
                .Q7           (q[6]),
                .Q8           (q[7]),     // oldest bit = first received
                .SHIFTOUT1    (),
                .SHIFTOUT2    (),
                .BITSLIP      (bitslip),
                .CE1          (1'b1),
                .CE2          (1'b1),
                .CLKDIVP      (1'b0),
                .CLK          (clk_ser),
                .CLKB         (~clk_ser),
                .CLKDIV       (adc_clk),
                .OCLK         (1'b0),
                .OCLKB        (1'b0),
                .DYNCLKDIVSEL (1'b0),
                .DYNCLKSEL    (1'b0),
                .D            (1'b0),
                .DDLY         (dly_data),
                .OFB          (1'b0),
                .RST          (rx_rst_r),
                .SHIFTIN1     (1'b0),
                .SHIFTIN2     (1'b0)
            );

            assign lane_q[8*lane +: 8] = LANE_INVERT[lane] ? ~q : q;
        end
    endgenerate

    // One fabric register after the ISERDES keeps all nine lanes cycle aligned.
    always @(posedge adc_clk) begin
        d0_word  <= lane_q[31:0];
        d1_word  <= lane_q[63:32];
        fco_word <= lane_q[71:64];
    end

endmodule

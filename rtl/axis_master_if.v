//------------------------------------------------------------------------------
// axis_master_if.v                                       SYNTHESIZABLE HARDWARE
//
// AXI4-Stream master for a source that cannot be paused (an ADC).
//
//   * output register + skid register (two beats of storage)
//   * m_axis_tvalid never depends on m_axis_tready
//   * tdata / tlast / tuser are held while tvalid && !tready
//   * a sample that arrives while both registers are full and no transfer
//     happens in that cycle is dropped and counted (overflow)
//   * tlast on every packet_len-th transferred beat; packet_len is latched at
//     the first beat of each packet; packet_len = 0 disables tlast
//   * enable low: the packet in progress is completed, then the stream stops
//   * tuser[0] = one or more samples were dropped just before this beat
//     tuser[1] = frame alignment was lost and regained just before this beat
//   * tkeep = 8'hFF
//------------------------------------------------------------------------------
`timescale 1ns / 1ps

module axis_master_if (
    input  wire        clk,
    input  wire        rst,            // synchronous, active high

    input  wire        enable,         // synchronous to clk
    input  wire [15:0] packet_len,     // beats per packet, 0 = no tlast

    input  wire [63:0] s_data,         // {CH-D, CH-C, CH-B, CH-A}
    input  wire        s_valid,        // one sample per clk while aligned
    input  wire        s_frame_err,    // 1-cycle pulse from the alignment FSM

    output wire [63:0] m_axis_tdata,
    output wire        m_axis_tvalid,
    input  wire        m_axis_tready,
    output wire        m_axis_tlast,
    output wire [7:0]  m_axis_tkeep,
    output wire [1:0]  m_axis_tuser,

    output reg         streaming,      // a packet is open or enable is high
    output reg         overflow,       // sticky: at least one sample dropped
    output reg  [31:0] overflow_cnt    // dropped samples (saturating)
);

    // {tuser[1], tuser[0], tlast, tdata}
    reg  [66:0] out_reg;
    reg  [66:0] skid_reg;
    reg         out_valid;
    reg         skid_valid;

    reg  [15:0] beat_cnt;
    reg  [15:0] len_q;
    reg         ovf_pend;
    reg         ferr_pend;

    wire        run     = enable | (beat_cnt != 16'd0);
    wire        take    = run & s_valid;
    wire        xfer    = out_valid & m_axis_tready;
    wire        room    = ~skid_valid | xfer;
    wire        push    = take & room;
    wire        drop    = take & ~room;

    wire [15:0] len_eff = (beat_cnt == 16'd0) ? packet_len : len_q;
    wire        last    = (len_eff != 16'd0) && (beat_cnt == len_eff - 16'd1);

    wire [66:0] new_word = {ferr_pend | s_frame_err, ovf_pend, last, s_data};

    assign m_axis_tdata  = out_reg[63:0];
    assign m_axis_tlast  = out_reg[64];
    assign m_axis_tuser  = out_reg[66:65];
    assign m_axis_tkeep  = 8'hFF;
    assign m_axis_tvalid = out_valid;

    // Output register and skid register
    always @(posedge clk) begin
        if (rst) begin
            out_valid  <= 1'b0;
            skid_valid <= 1'b0;
            out_reg    <= 67'd0;
            skid_reg   <= 67'd0;
        end else if (xfer | ~out_valid) begin
            if (skid_valid) begin
                out_reg    <= skid_reg;
                out_valid  <= 1'b1;
                skid_valid <= push;
                if (push) begin
                    skid_reg <= new_word;
                end
            end else begin
                out_valid <= push;
                if (push) begin
                    out_reg <= new_word;
                end
            end
        end else if (push) begin
            skid_reg   <= new_word;
            skid_valid <= 1'b1;
        end
    end

    // Packet framing
    always @(posedge clk) begin
        if (rst) begin
            beat_cnt  <= 16'd0;
            len_q     <= 16'd0;
            streaming <= 1'b0;
        end else begin
            streaming <= run;
            if (push) begin
                if (beat_cnt == 16'd0) begin
                    len_q <= packet_len;
                end
                if (last || (len_eff == 16'd0)) begin
                    beat_cnt <= 16'd0;
                end else begin
                    beat_cnt <= beat_cnt + 16'd1;
                end
            end
        end
    end

    // Discontinuity markers and overflow accounting
    always @(posedge clk) begin
        if (rst) begin
            ovf_pend     <= 1'b0;
            ferr_pend    <= 1'b0;
            overflow     <= 1'b0;
            overflow_cnt <= 32'd0;
        end else begin
            if (!run || push) begin
                ovf_pend <= 1'b0;
            end else if (drop) begin
                ovf_pend <= 1'b1;
            end

            if (!run || push) begin
                ferr_pend <= 1'b0;
            end else if (s_frame_err) begin
                ferr_pend <= 1'b1;
            end

            if (drop) begin
                overflow <= 1'b1;
                if (overflow_cnt != 32'hFFFF_FFFF) begin
                    overflow_cnt <= overflow_cnt + 32'd1;
                end
            end
        end
    end

endmodule

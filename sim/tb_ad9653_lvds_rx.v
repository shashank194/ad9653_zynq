//------------------------------------------------------------------------------
// tb_ad9653_lvds_rx.v                            SIMULATION ONLY - unit testbench
//
// ad9653_model -> ad9653_lvds_rx, with the Xilinx unisim models of IBUFDS,
// IDELAYE2, IDELAYCTRL, ISERDESE2, BUFIO and BUFR.  The testbench itself slips
// the ISERDES until the FCO word reads 8'hF0, then compares the lane words
// with what the model sent.  Compile with glbl and -L unisims_ver.
//------------------------------------------------------------------------------
`timescale 1ns / 1ps

module tb_ad9653_lvds_rx;

    parameter integer BITWISE_MODE = 0;

    reg  ref_clk = 1'b0;
    reg  rst     = 1'b1;
    reg  pdwn    = 1'b0;
    reg  bitslip = 1'b0;
    reg  [8:0] dly_ld  = 9'd0;
    reg  [4:0] dly_tap = 5'd0;

    wire dco_p, dco_n, fco_p, fco_n;
    wire [3:0] d0_p, d0_n, d1_p, d1_n;
    wire adc_clk, adc_rst, rx_rst, dco_lost, idelay_rdy;
    wire [7:0]  fco_word;
    wire [31:0] d0_word, d1_word;
    wire [44:0] dly_tap_rb;

    always #2.5 ref_clk = ~ref_clk;

    ad9653_model #(
        .T_SAMPLE_NS  (8.0),
        .BITWISE_MODE (BITWISE_MODE)
    ) adc (
        .pdwn(pdwn), .dco_p(dco_p), .dco_n(dco_n), .fco_p(fco_p), .fco_n(fco_n),
        .d0_p(d0_p), .d0_n(d0_n), .d1_p(d1_p), .d1_n(d1_n)
    );

    ad9653_lvds_rx #(
        .IDELAY_INIT (0)
    ) dut (
        .dco_p(dco_p), .dco_n(dco_n), .fco_p(fco_p), .fco_n(fco_n),
        .d0_p(d0_p), .d0_n(d0_n), .d1_p(d1_p), .d1_n(d1_n),
        .ref_clk_200(ref_clk), .rst(rst),
        .dly_clk(ref_clk), .dly_ld(dly_ld), .dly_tap(dly_tap), .dly_tap_rb(dly_tap_rb),
        .adc_clk(adc_clk), .adc_rst(adc_rst), .rx_rst(rx_rst), .dco_lost(dco_lost),
        .bitslip(bitslip),
        .fco_word(fco_word), .d0_word(d0_word), .d1_word(d1_word),
        .idelay_rdy(idelay_rdy)
    );

    integer errors = 0;

    // DCO / FCO relationship at the ADC pins
    realtime t_dco_rise = 0, t_dco_prev = 0, t_fco_rise = 0, t_fco_prev = 0;
    realtime dco_period = 0, fco_period = 0, fco_to_dco = 0;
    reg      fco_pending = 1'b0;

    always @(posedge dco_p) begin
        t_dco_prev = t_dco_rise;
        t_dco_rise = $realtime;
        dco_period = t_dco_rise - t_dco_prev;
        if (fco_pending) begin
            fco_to_dco  = t_dco_rise - t_fco_rise;
            fco_pending = 1'b0;
        end
    end

    always @(posedge fco_p) begin
        t_fco_prev  = t_fco_rise;
        t_fco_rise  = $realtime;
        fco_period  = t_fco_rise - t_fco_prev;
        fco_pending = 1'b1;
    end

    // adc_clk period
    realtime t_adc_rise = 0, adc_period = 0;
    always @(posedge adc_clk) begin
        adc_period = $realtime - t_adc_rise;
        t_adc_rise = $realtime;
    end

    // What the model sent, most recent 16 samples
    reg [63:0] sent [0:15];
    integer    sent_wr = 0;
    always @(adc.sample_start) begin
        sent[sent_wr % 16] = adc.sample_bus;
        sent_wr = sent_wr + 1;
    end

    // Rebuild {D,C,B,A} from the received lane words (reference, not the DUT)
    function [63:0] rebuild;
        input [31:0] w0;
        input [31:0] w1;
        integer c;
        integer b;
        begin
            for (c = 0; c < 4; c = c + 1) begin
                if (BITWISE_MODE != 0) begin
                    for (b = 0; b < 8; b = b + 1) begin
                        rebuild[16*c + 2*b]     = w0[8*c + b];
                        rebuild[16*c + 2*b + 1] = w1[8*c + b];
                    end
                end else begin
                    rebuild[16*c +: 16] = {w1[8*c +: 8], w0[8*c +: 8]};
                end
            end
        end
    endfunction

    function integer find_sent;
        input [63:0] value;
        integer k;
        begin
            find_sent = -1;
            for (k = 0; k < 16; k = k + 1) begin
                if (sent[k] === value) begin
                    find_sent = k;
                end
            end
        end
    endfunction

    task slip_until_aligned;
        output integer slips;
        integer guard;
        begin
            slips = 0;
            guard = 0;
            repeat (8) @(posedge adc_clk);
            while ((fco_word !== 8'hF0) && (guard < 16)) begin
                bitslip <= 1'b1;
                @(posedge adc_clk);
                bitslip <= 1'b0;
                repeat (8) @(posedge adc_clk);
                slips = slips + 1;
                guard = guard + 1;
            end
            if (fco_word !== 8'hF0) begin
                errors = errors + 1;
                $display("ERROR: FCO word never reached F0 (last %h)", fco_word);
            end
        end
    endtask

    task check_data;
        input integer count;
        integer n;
        integer mismatches;
        reg [63:0] got;
        begin
            mismatches = 0;
            for (n = 0; n < count; n = n + 1) begin
                @(posedge adc_clk);
                #0.1;
                got = rebuild(d0_word, d1_word);
                if ((fco_word !== 8'hF0) || (find_sent(got) < 0)) begin
                    mismatches = mismatches + 1;
                end
            end
            if (mismatches != 0) begin
                errors = errors + 1;
                $display("ERROR: %0d of %0d words did not match the model", mismatches, count);
            end
        end
    endtask

    integer slips;
    integer phase;
    integer tap;
    integer lane;
    integer good_taps;
    integer mismatch_at_tap;
    reg [63:0] probe;

    initial begin
        // 1. Reset sequence
        #200;
        rst = 1'b0;
        wait (idelay_rdy);
        wait (!adc_rst);
        wait (!rx_rst);
        if (dco_lost) begin
            errors = errors + 1;
            $display("ERROR: dco_lost high with DCO running");
        end
        $display("  1 reset released: IDELAYCTRL ready, ISERDES reset released at %0t", $time);

        // 2. Clock relationship
        repeat (20) @(posedge adc_clk);
        if ((dco_period < 1.999) || (dco_period > 2.001)) begin
            errors = errors + 1;
            $display("ERROR: DCO period %f ns", dco_period);
        end
        if ((fco_period < 7.999) || (fco_period > 8.001)) begin
            errors = errors + 1;
            $display("ERROR: FCO period %f ns", fco_period);
        end
        if ((adc_period < 7.999) || (adc_period > 8.001)) begin
            errors = errors + 1;
            $display("ERROR: adc_clk period %f ns", adc_period);
        end
        if ((fco_to_dco < 0.499) || (fco_to_dco > 0.501)) begin
            errors = errors + 1;
            $display("ERROR: FCO rise to DCO rise %f ns, expected tSAMPLE/16 = 0.5", fco_to_dco);
        end
        $display("  2 clocks: DCO %.3f ns (4 fs), FCO %.3f ns (fs), adc_clk %.3f ns, FCO->DCO %.3f ns",
                 dco_period, fco_period, adc_period, fco_to_dco);

        // 3. Deserialisation after manual alignment
        slip_until_aligned(slips);
        check_data(200);
        $display("  3 aligned after %0d BITSLIP pulses, fco_word = %h, 200 words match the model",
                 slips, fco_word);

        // 4. Every frame phase: shift the ADC frame by one bit, eight times
        for (phase = 0; phase < 8; phase = phase + 1) begin
            adc.slip_req = 1'b1;
            wait (!adc.slip_req);
            repeat (8) @(posedge adc_clk);   // ISERDES + register latency
            if (fco_word === 8'hF0) begin
                errors = errors + 1;
                $display("ERROR: frame shift %0d not visible in the FCO word", phase);
            end
            slip_until_aligned(slips);
            check_data(100);
            $display("  4 frame shifted by one bit (%0d of 8): %0d BITSLIP pulses, data correct",
                     phase + 1, slips);
        end

        // 5. IDELAY tap load and read-back on every lane
        for (lane = 0; lane < 9; lane = lane + 1) begin
            @(posedge ref_clk);
            dly_tap <= lane + 3;
            dly_ld  <= 9'd1 << lane;
            @(posedge ref_clk);
            dly_ld  <= 9'd0;
        end
        repeat (4) @(posedge ref_clk);
        for (lane = 0; lane < 9; lane = lane + 1) begin
            if (dly_tap_rb[5*lane +: 5] !== lane + 3) begin
                errors = errors + 1;
                $display("ERROR: lane %0d tap read-back %0d", lane, dly_tap_rb[5*lane +: 5]);
            end
        end
        $display("  5 IDELAY taps loaded and read back on 9 lanes");

        // 6. Tap sweep on all lanes: where does the data eye sit?
        good_taps = 0;
        for (tap = 0; tap < 32; tap = tap + 1) begin
            @(posedge ref_clk);
            dly_tap <= tap;
            dly_ld  <= 9'h1FF;
            @(posedge ref_clk);
            dly_ld  <= 9'd0;
            repeat (12) @(posedge adc_clk);
            mismatch_at_tap = 0;
            repeat (40) begin
                @(posedge adc_clk);
                #0.1;
                probe = rebuild(d0_word, d1_word);
                if ((fco_word !== 8'hF0) || (find_sent(probe) < 0)) begin
                    mismatch_at_tap = mismatch_at_tap + 1;
                end
            end
            if (mismatch_at_tap == 0) begin
                good_taps = good_taps + 1;
            end
            $display("      tap %2d : %0s", tap, (mismatch_at_tap == 0) ? "pass" : "FAIL (outside the eye for this frame position)");
        end
        if (good_taps == 0) begin
            errors = errors + 1;
            $display("ERROR: no IDELAY tap gave correct data");
        end
        $display("  6 IDELAY sweep: %0d of 32 taps capture correctly without re-slipping", good_taps);

        // 7. DCO stops (ADC power-down) and restarts: the receiver must be held
        //    in reset while the clock is missing and come back on its own.
        @(posedge ref_clk);
        dly_tap <= 5'd5;
        dly_ld  <= 9'h1FF;
        @(posedge ref_clk);
        dly_ld  <= 9'd0;
        slip_until_aligned(slips);
        pdwn = 1'b1;
        #400;
        if (!dco_lost || !rx_rst) begin
            errors = errors + 1;
            $display("ERROR: DCO stopped but dco_lost=%b rx_rst=%b", dco_lost, rx_rst);
        end
        if (adc_rst) begin
            errors = errors + 1;
            $display("ERROR: adc_rst asserted by a DCO stop (only rx_rst should be)");
        end
        pdwn = 1'b0;
        #100;
        wait (!rx_rst);
        if (dco_lost) begin
            errors = errors + 1;
            $display("ERROR: dco_lost still high after the DCO restarted");
        end
        slip_until_aligned(slips);
        check_data(200);
        $display("  7 DCO stop/restart: dco_lost and rx_rst asserted, released after restart, data correct after %0d BITSLIP pulses", slips);

        if (errors == 0) begin
            $display("RESULT tb_ad9653_lvds_rx (BITWISE_MODE=%0d): PASS", BITWISE_MODE);
        end else begin
            $display("RESULT tb_ad9653_lvds_rx (BITWISE_MODE=%0d): FAIL (%0d errors)", BITWISE_MODE, errors);
        end
        $finish;
    end

    initial begin
        #400000;
        $display("RESULT tb_ad9653_lvds_rx: FAIL (timeout)");
        $finish;
    end

endmodule

// Stroboscopic monitor. The MMCM moves only the reference used by this
// instrument. The GT, its data clocks, and its reference stay untouched.
module txpi_phase_monitor (
    input wire mgmt_clk,
    input wire ref_clk,
    input wire measured_clk
);
    wire ref_feedback, ref_feedback_global, sample_raw, sample_clk;
    wire phase_done, ref_locked;
    wire [1:0] phase_command;
    reg phase_ack = 1'b0;
    reg phase_busy = 1'b0;
    reg phase_enable = 1'b0;
    reg phase_direction = 1'b0;
    (* ASYNC_REG = "TRUE" *) reg [1:0] lock_sync = 2'b00;

    MMCME4_ADV #(
        .CLKIN1_PERIOD(12.412), .DIVCLK_DIVIDE(1),
        .CLKFBOUT_MULT_F(16.0), .CLKOUT0_DIVIDE_F(16.0),
        .CLKOUT0_USE_FINE_PS("TRUE")
    ) sample_mmcm (
        .CLKIN1(ref_clk), .CLKIN2(1'b0), .CLKINSEL(1'b1),
        .CLKFBIN(ref_feedback_global), .CLKFBOUT(ref_feedback),
        .CLKOUT0(sample_raw), .LOCKED(ref_locked),
        .PSCLK(mgmt_clk), .PSEN(phase_enable),
        .PSINCDEC(phase_direction), .PSDONE(phase_done),
        .DCLK(1'b0), .DEN(1'b0), .DWE(1'b0), .DADDR(7'b0), .DI(16'b0),
        .CDDCREQ(1'b0), .PWRDWN(1'b0), .RST(1'b0)
    );
    BUFG feedback_buffer (.I(ref_feedback), .O(ref_feedback_global));
    BUFG sample_buffer (.I(sample_raw), .O(sample_clk));

    node_pi_control_vio control_vio (
        .clk(mgmt_clk),
        .probe_in0({lock_sync[1], phase_busy, phase_ack}),
        .probe_out0(phase_command)
    );

    always @(posedge mgmt_clk) begin
        lock_sync <= {lock_sync[0], ref_locked};
        phase_enable <= 1'b0;
        if (!lock_sync[1]) begin
            phase_busy <= 1'b0;
            phase_ack <= phase_command[0];
        end else if (phase_busy) begin
            if (phase_done) begin
                phase_busy <= 1'b0;
                phase_ack <= ~phase_ack;
            end
        end else if (phase_command[0] != phase_ack) begin
            phase_direction <= phase_command[1];
            phase_enable <= 1'b1;
            phase_busy <= 1'b1;
        end
    end

    // Capture each physical tap directly. Raw per-tap counts preserve bubble
    // and saturation information and leave calibration to the readout.
    wire [63:0] taps;
    genvar block_no;
    generate for (block_no = 0; block_no < 8; block_no = block_no + 1) begin : delay_chain
        wire carry_in;
        if (block_no == 0) assign carry_in = measured_clk;
        else assign carry_in = taps[8*block_no-1];
        (* DONT_TOUCH = "TRUE" *) CARRY8 #(.CARRY_TYPE("SINGLE_CY8")) delay_cell (
            .CI(carry_in), .CI_TOP(1'b0), .DI(8'b0), .S(8'hff),
            .CO(taps[8*block_no +: 8]), .O()
        );
    end endgenerate

    (* DONT_TOUCH = "TRUE" *) reg [63:0] tap_sample;
    reg [63:0] tap_settled;
    always @(posedge sample_clk) begin
        tap_sample <= taps;
        tap_settled <= tap_sample;
    end

    // The clock ratio is 5:2. Accumulate on one of the two alternating U41
    // sample edges, so the two TX clock phases never share a histogram.
    // The parity is arbitrary at power-up and then runs continuously.
    wire capture_request;
    reg capture_ack = 1'b0;
    reg capture_busy = 1'b0;
    reg sample_parity = 1'b0;
    reg [11:0] samples_taken = 12'b0;
    wire capture_start = !capture_busy && (capture_request != capture_ack);
    wire capture_sample = capture_busy && sample_parity;
    wire [831:0] counts;
    genvar tap_no;
    generate for (tap_no = 0; tap_no < 64; tap_no = tap_no + 1) begin : tap_counter
        reg [12:0] high_count = 13'b0;
        always @(posedge sample_clk) begin
            if (capture_start)
                high_count <= 0;
            else if (capture_sample && tap_settled[tap_no])
                high_count <= high_count + 1'b1;
        end
        assign counts[13*tap_no +: 13] = high_count;
    end endgenerate

    always @(posedge sample_clk) begin
        sample_parity <= ~sample_parity;
        if (capture_start) begin
            samples_taken <= 0;
            capture_busy <= 1'b1;
        end else if (capture_sample) begin
            if (&samples_taken) begin
                capture_busy <= 1'b0;
                capture_ack <= ~capture_ack;
            end
            samples_taken <= samples_taken + 1'b1;
        end
    end

    node_pi_capture_vio capture_vio (
        .clk(sample_clk), .probe_in0({capture_busy, capture_ack}),
        .probe_in1(counts[0 +: 208]), .probe_in2(counts[208 +: 208]),
        .probe_in3(counts[416 +: 208]), .probe_in4(counts[624 +: 208]),
        .probe_out0(capture_request)
    );
endmodule

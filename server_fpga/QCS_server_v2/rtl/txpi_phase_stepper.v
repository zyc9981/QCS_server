// TXUSRCLK2-domain controller for bounded, discrete TX PI phase moves.
// One request is a signed count of PI code units. The request toggle and
// signed payload must remain stable until ack_toggle matches request_toggle.
module txpi_phase_stepper (
    input  wire              clk,
    input  wire              tx_ready,
    input  wire              request_toggle,
    input  wire signed [7:0]  phase_delta,
    output reg               ack_toggle = 1'b0,
    output reg               error_toggle = 1'b0,
    output reg        [4:0]  step_size = 5'b0,
    output reg               enable = 1'b0
);
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg [1:0] request_sync = 2'b0;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg [1:0] ready_sync = 2'b0;
    wire tx_available = ready_sync[1];
    reg signed [8:0] phase_total = 9'sd0;
    reg [6:0] remaining = 7'd0;
    reg direction = 1'b0;
    reg [1:0] pulse_count = 2'd0;
    reg gap_cycle = 1'b0;
    reg busy = 1'b0;
    reg request_pending = 1'b0;
    reg signed [7:0] pending_delta = 8'sd0;
    reg pending_toggle = 1'b0;

    always @(posedge clk) begin
        request_sync <= {request_sync[0], request_toggle};
        ready_sync <= {ready_sync[0], tx_ready};
        enable <= 1'b0;

        if (!tx_available) begin
            // Capture an outstanding request, then report its reset failure
            // on the next TXUSRCLK2 edge. Separating detection from response
            // keeps the acknowledgement toggle off the error-update path.
            if (request_pending) begin
                error_toggle <= ~error_toggle;
                ack_toggle <= pending_toggle;
                request_pending <= 1'b0;
            end else if (request_sync[1] != ack_toggle) begin
                pending_delta <= phase_delta;
                pending_toggle <= request_sync[1];
                request_pending <= 1'b1;
            end
            phase_total <= 9'sd0;
            remaining <= 0;
            pulse_count <= 0;
            gap_cycle <= 0;
            busy <= 0;
        end else if (!busy && request_pending) begin
            request_pending <= 1'b0;
            if (($signed(phase_total) + $signed(pending_delta)) > 9'sd64 ||
                ($signed(phase_total) + $signed(pending_delta)) < -9'sd64) begin
                // Keep the whole requested move inside the +/-64 code window.
                error_toggle <= ~error_toggle;
                ack_toggle <= pending_toggle;
            end else begin
                remaining <= pending_delta[7] ? -pending_delta : pending_delta;
                direction <= !pending_delta[7];
                phase_total <= phase_total + pending_delta;
                busy <= 1'b1;
            end
        end else if (!busy && request_sync[1] != ack_toggle) begin
            pending_delta <= phase_delta;
            pending_toggle <= request_sync[1];
            request_pending <= 1'b1;
        end else if (busy) begin
            if (pulse_count != 0) begin
                enable <= 1'b1;
                pulse_count <= pulse_count - 1'b1;
                if (pulse_count == 1)
                    gap_cycle <= 1'b1;
            end else if (gap_cycle) begin
                // One full low TXUSRCLK2 cycle between successive steps.
                gap_cycle <= 1'b0;
            end else if (remaining != 0) begin
                step_size <= {direction,
                    (remaining > 15 ? 4'd15 : remaining[3:0])};
                remaining <= remaining > 15 ? remaining - 15 : 0;
                // UG578 PI-code stepping: TXPIPPMEN high for
                // TXPI_SYNFREQ_PPM + 2 cycles. The generated GT is set to 1,
                // so this cycle plus two more gives exactly three cycles.
                pulse_count <= 2;
                enable <= 1'b1;
            end else begin
                busy <= 1'b0;
                ack_toggle <= request_sync[1];
            end
        end
    end
endmodule

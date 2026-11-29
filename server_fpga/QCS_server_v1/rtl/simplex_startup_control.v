// 200 MHz init clock. Independent RX: enable_stop is NEVER wired to RX reset,
// CDR hold, or receiver clocks. It starts ONLY the local payload timer.
module simplex_startup_control (
    input wire clk,
    input wire [63:0] config_word,
    input wire enable_stop,
    input wire preloaded,
    input wire [31:0] queued_words,
    input wire [32:0] diag,
    input wire tx_first, rx_first,
    input wire [31:0] tx_words, tx_packets, rx_words, rx_packets,
    input wire [7:0] fifo_status,
    input wire gate_tx,
    output wire trial_reset,
    output reg payload_gate = 0,
    output wire fifo_clear,
    output wire [255:0] status, times, metrics, events
);
    // config: [31:0] guard cycles from enable STOP; [32] arm toggle;
    // [33] abort/close gate; [34] external FIFO clear (NOT Aurora/GT reset).
    assign trial_reset = 1'b0;
    assign fifo_clear = config_word[34];
    localparam IDLE=0, WAIT_ENABLE=1, GUARD=3, RUN=4, REJECT=5;
    localparam [31:0] NEVER=32'hFFFFFFFF;
    reg [3:0] state=IDLE;
    reg seen_start=0, rejected=0, timed=0;
    reg [31:0] guard_ticks=0, guard_count=0, elapsed=0;
    reg [31:0] trial_id=0, preload_at_start=0;
    reg [31:0] tx_up_time=NEVER, gate_time=NEVER, first_tx_time=NEVER;
    reg [31:0] rx_reset_time=NEVER, block_time=NEVER, lane_time=NEVER;
    reg [31:0] channel_time=NEVER, first_rx_time=NEVER;
    reg [31:0] cdr_time=NEVER, resetdone_time=NEVER, diag_at_first=0;
    reg [4:0] seen_errors=0;
    reg [32:0] previous_diag=0;
    reg [31:0] diag_at_enable=0, rx_reset_rises=0, resetdone_falls=0;
    reg [31:0] cdr_falls=0, block_falls=0, channel_falls=0, tx_channel_falls=0;
    reg [31:0] enable_count=0;
    wire active=state==WAIT_ENABLE || state==GUARD || state==RUN;
    always @(posedge clk) begin
        seen_start <= config_word[32];
        previous_diag <= diag;
        if (config_word[33]) begin
            state<=IDLE; payload_gate<=0; timed<=0;
        end else if (config_word[32]!=seen_start) begin
            payload_gate<=0;
            if (!preloaded || fifo_clear || state!=IDLE) begin
                rejected<=1; state<=REJECT;
            end else begin
                state<=WAIT_ENABLE; timed<=0;
                guard_ticks<=config_word[31:0]; guard_count<=0; elapsed<=0;
                trial_id<=trial_id+1'b1; preload_at_start<=queued_words; rejected<=0;
                tx_up_time<=NEVER; gate_time<=NEVER; first_tx_time<=NEVER;
                rx_reset_time<=NEVER; block_time<=NEVER; lane_time<=NEVER;
                channel_time<=NEVER; first_rx_time<=NEVER;
                cdr_time<=NEVER; resetdone_time<=NEVER; diag_at_first<=0;
                seen_errors<=0; diag_at_enable<=0;
                rx_reset_rises<=0; resetdone_falls<=0; cdr_falls<=0;
                block_falls<=0; channel_falls<=0; tx_channel_falls<=0; enable_count<=0;
            end
        end else begin
            if (active) begin
                seen_errors<=seen_errors | diag[9:5];
                if (diag[27] && !previous_diag[27]) rx_reset_rises<=rx_reset_rises+1'b1;
                if (!diag[22] && previous_diag[22]) resetdone_falls<=resetdone_falls+1'b1;
                if (!diag[23] && previous_diag[23]) cdr_falls<=cdr_falls+1'b1;
                if (!diag[29] && previous_diag[29]) block_falls<=block_falls+1'b1;
                if (!diag[2] && previous_diag[2]) channel_falls<=channel_falls+1'b1;
                if (!diag[1] && previous_diag[1]) tx_channel_falls<=tx_channel_falls+1'b1;
            end
            if (state==WAIT_ENABLE && enable_stop) begin
                elapsed<=0; guard_count<=0; timed<=1;
                diag_at_enable<=diag[31:0]; enable_count<=enable_count+1'b1;
                // Already-high statuses are explicitly timestamped zero.
                if (diag[1]) tx_up_time<=0;
                if (diag[23]) cdr_time<=0;
                if (diag[22]) resetdone_time<=0;
                if (!diag[27]) rx_reset_time<=0;
                if (diag[29]) block_time<=0;
                if (diag[4]) lane_time<=0;
                if (diag[2]) channel_time<=0;
                if (guard_ticks==0) begin
                    payload_gate<=1; gate_time<=0; state<=RUN;
                end else state<=GUARD;
            end else if (active && timed) begin
                if (elapsed!=32'hFFFFFFFE) elapsed<=elapsed+1'b1;
                // Next edge is tick elapsed+1 relative to the STOP detector edge.
                if (tx_up_time==NEVER && diag[1]) tx_up_time<=elapsed+1'b1;
                if (cdr_time==NEVER && diag[23]) cdr_time<=elapsed+1'b1;
                if (resetdone_time==NEVER && diag[22]) resetdone_time<=elapsed+1'b1;
                if (rx_reset_time==NEVER && !diag[27]) rx_reset_time<=elapsed+1'b1;
                if (block_time==NEVER && diag[29]) block_time<=elapsed+1'b1;
                if (lane_time==NEVER && diag[4]) lane_time<=elapsed+1'b1;
                if (channel_time==NEVER && diag[2]) channel_time<=elapsed+1'b1;
                if (first_tx_time==NEVER && tx_first) begin
                    first_tx_time<=elapsed+1'b1; diag_at_first<=diag[31:0];
                end
                if (first_rx_time==NEVER && rx_first) first_rx_time<=elapsed+1'b1;
                if (state==GUARD) begin
                    guard_count<=guard_count+1'b1;
                    if (guard_count==guard_ticks-1) begin
                        payload_gate<=1; gate_time<=elapsed+1'b1; state<=RUN;
                    end
                end
            end
        end
    end
    assign status[32:0]=diag;
    assign status[36:33]=state;
    assign status[37]=trial_reset;
    assign status[38]=payload_gate;
    assign status[39]=gate_tx;
    assign status[40]=fifo_clear;
    assign status[41]=preloaded;
    assign status[49:42]=fifo_status;
    assign status[50]=active;
    assign status[51]=rejected;
    assign status[56:52]=seen_errors;
    assign status[63:57]=0;
    assign status[95:64]=elapsed;
    assign status[127:96]=guard_ticks;
    assign status[159:128]=guard_count;
    assign status[191:160]=trial_id;
    assign status[223:192]=preload_at_start;
    assign status[255:224]=32'h42555231; // BUR1
    assign times={first_rx_time,channel_time,lane_time,block_time,rx_reset_time,
                  first_tx_time,gate_time,tx_up_time};
    assign metrics={diag_at_first,resetdone_time,cdr_time,rx_packets,rx_words,
                    tx_packets,tx_words,queued_words};
    // Count transitions from ARM (before darkness) until trial completion.
    assign events={enable_count,tx_channel_falls,channel_falls,block_falls,
                   cdr_falls,resetdone_falls,rx_reset_rises,diag_at_enable};
endmodule

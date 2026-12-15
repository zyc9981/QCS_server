// Passive monitor. No signal from this module controls any production block.
// FPGA INIT state only: no asynchronous reset sourced by clock/control logic.
module timing_frequency_monitor #(
    parameter integer COUNTER_BITS = 32,
    parameter integer WINDOW_TICKS = 200000000,
    parameter integer STALE_TICKS = 200000
)(
    input wire timing_clk,
    input wire ref_clk,
    output wire [255:0] status
);
    localparam [31:0] GATE_LENGTH = WINDOW_TICKS;
    reg [COUNTER_BITS-1:0] timing_binary = 0;
    reg [COUNTER_BITS-1:0] timing_gray = 0;
    wire [COUNTER_BITS-1:0] timing_next = timing_binary + 1'b1;
    always @(posedge timing_clk) begin
        timing_binary <= timing_next;
        timing_gray <= timing_next ^ (timing_next >> 1);
    end
    (* ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO" *)
    reg [COUNTER_BITS-1:0] gray_meta = 0, gray_sync = 0, gray_safe = 0;
    always @(posedge ref_clk) begin
        gray_meta <= timing_gray;
        gray_sync <= gray_meta;
        gray_safe <= gray_sync;
    end
    function [COUNTER_BITS-1:0] gray_decode;
        input [COUNTER_BITS-1:0] g;
        integer i;
        begin
            gray_decode[COUNTER_BITS-1] = g[COUNTER_BITS-1];
            for(i=COUNTER_BITS-2;i>=0;i=i-1)
                gray_decode[i] = gray_decode[i+1] ^ g[i];
        end
    endfunction
    wire [COUNTER_BITS-1:0] observed = gray_decode(gray_safe);
    reg [COUNTER_BITS-1:0] previous_window = 0, previous_tick = 0;
    reg [31:0] gate_ticks = 0, sample_sequence = 0, last_count = 0;
    reg [31:0] stale_ticks = 0;
    reg [31:0] stopped_episodes = 0;
    reg stopped = 1'b1, valid = 1'b0, window_primed = 1'b0;
    reg [63:0] ref_ticks = 0, sample_ref_ticks = 0;
    always @(posedge ref_clk) begin
        ref_ticks <= ref_ticks + 1'b1;
        previous_tick <= observed;
        if(observed != previous_tick) begin
            stale_ticks <= 0;
            stopped <= 1'b0;
        end else if(stale_ticks < STALE_TICKS-1) begin
            stale_ticks <= stale_ticks + 1'b1;
        end else begin
            stopped <= 1'b1;
            if(!stopped) stopped_episodes <= stopped_episodes + 1'b1;
        end
        if(gate_ticks == WINDOW_TICKS-1) begin
            gate_ticks <= 0;
            // Subtract in COUNTER_BITS modulo arithmetic, then zero extend.
            last_count <= (observed - previous_window) & {COUNTER_BITS{1'b1}};
            previous_window <= observed;
            sample_ref_ticks <= ref_ticks + 1'b1;
            sample_sequence <= sample_sequence + 1'b1;
            valid <= window_primed;
            window_primed <= 1'b1;
        end else gate_ticks <= gate_ticks + 1'b1;
    end
    // Atomic sampled count/sequence/timestamp on ref_clk. Live flags are separate.
    assign status = {32'h54494D31, sample_sequence, sample_ref_ticks,
                     GATE_LENGTH, last_count, stopped_episodes,
                     30'b0, valid, !stopped};
endmodule

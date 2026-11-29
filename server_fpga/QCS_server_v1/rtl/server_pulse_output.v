// Independent pulse branch. Does not drive the existing controller or OUT9.
module server_pulse_output (
    input wire timing_clk,
    input wire mgmt_clk,
    input wire [255:0] timing_status,
    output wire pulse_out
);
    wire [31:0] pulse_command;
    wire [127:0] pulse_status;
    (* DONT_TOUCH="TRUE" *) server_pulse_vio pulse_probe (
        .clk(mgmt_clk), .probe_in0(pulse_status), .probe_out0(pulse_command)
    );
    // Existing passive meter samples one second against the 200 MHz U31.
    // Qualify the 10 MHz source before allowing the new multiplier to run.
    wire reference_ok = timing_status[1:0] == 2'b11 &&
                        timing_status[95:64] >= 32'd9990000 &&
                        timing_status[95:64] <= 32'd10010000;
    wire feedback_raw, feedback, fast_raw, fast_clk, word_clk, locked;
    MMCME4_BASE #(
        .BANDWIDTH("OPTIMIZED"), .CLKIN1_PERIOD(100.0),
        .DIVCLK_DIVIDE(1), .CLKFBOUT_MULT_F(120.0),
        .CLKOUT0_DIVIDE_F(2.0), .STARTUP_WAIT("FALSE")
    ) pulse_mmcm (
        .CLKIN1(timing_clk), .CLKFBIN(feedback), .RST(!reference_ok), .PWRDWN(1'b0),
        .CLKFBOUT(feedback_raw), .CLKOUT0(fast_raw), .LOCKED(locked),
        .CLKFBOUTB(), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(),
        .CLKOUT2(), .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(),
        .CLKOUT4(), .CLKOUT5(), .CLKOUT6()
    );
    BUFG feedback_buffer (.I(feedback_raw), .O(feedback));
    BUFG serial_clock_buffer (.I(fast_raw), .O(fast_clk));
    BUFGCE_DIV #(.BUFGCE_DIVIDE(4)) word_clock_buffer (
        .I(fast_raw), .CE(1'b1), .CLR(!locked), .O(word_clk)
    );
    // Asynchronous assertion and synchronous release in the serializer domain.
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg [3:0] reset_pipe=4'b1111;
    always @(posedge word_clk or negedge locked) begin
        if (!locked) reset_pipe <= 4'b1111;
        else reset_pipe <= {reset_pipe[2:0],1'b0};
    end
    // The host holds the command until acknowledgement. Three sampling stages
    // plus a settling stage, with bounded source->first-stage bus delay in XDC.
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *)
    reg [31:0] cmd_meta=32'h00000105, cmd_sync=32'h00000105,
               cmd_safe=32'h00000105;
    reg [31:0] cmd_stable=32'h00000105;
    always @(posedge word_clk) begin
        cmd_meta <= pulse_command;
        cmd_sync <= cmd_meta;
        cmd_safe <= cmd_sync;
        cmd_stable <= cmd_safe;
    end
    wire [7:0] data, multiplier, pulse_bits, period_bits, error;
    wire enabled, ack, running;
    pulse_pattern pattern (
        .clk(word_clk), .reset(reset_pipe[3]), .command(cmd_stable), .data(data),
        .multiplier(multiplier), .pulse_bits(pulse_bits), .period_bits(period_bits),
        .enabled(enabled), .ack(ack), .error(error), .running(running)
    );
    wire serialized;
    OSERDESE3 #(.DATA_WIDTH(8), .SIM_DEVICE("ULTRASCALE_PLUS"), .INIT(1'b0)) serializer (
        .CLK(fast_clk), .CLKDIV(word_clk), .D(data), .RST(reset_pipe[3]),
        .T(1'b0), .T_OUT(), .OQ(serialized)
    );
    OBUF pulse_buffer (.I(serialized), .O(pulse_out));
    // Register the combinational diagnostic before crossing clock domains.
    reg running_sampled=0;
    always @(posedge word_clk) running_sampled <= running;
    // Stable applied values are read only after the acknowledgement settles.
    wire [39:0] applied = {multiplier,pulse_bits,period_bits,error,
                          5'b0,ack,enabled,running_sampled};
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *)
    reg [39:0] status_meta=0, status_sync=0, status_safe=0;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg [2:0] lock_sync=0, ready_sync=0;
    always @(posedge mgmt_clk) begin
        status_meta <= applied;
        status_sync <= status_meta;
        status_safe <= status_sync;
        lock_sync <= {lock_sync[1:0],locked};
        ready_sync <= {ready_sync[1:0],!reset_pipe[3]};
    end
    // [127:96]=PUL1, [95:64]=serial bits per input cycle (120),
    // [63:56]=multiplier, [55:48]=width, [47:40]=period, [39:32]=error,
    // [7]=ack, [6]=enabled, [5]=running, [2]=ready, [1]=ref_ok, [0]=locked.
    wire reporting_running = status_safe[0] && ready_sync[2] && reference_ok && lock_sync[2];
    assign pulse_status = {32'h50554C31,32'd120,status_safe[39:8],
                           24'b0,status_safe[2:1],reporting_running,2'b0,
                           ready_sync[2],reference_ok,lock_sync[2]};
endmodule

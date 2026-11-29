// J17 forwarding variant of the passive U24 OUT9 monitor.
module timing_clock_diagnostic (
    input wire timing_clk_p,
    input wire timing_clk_n,
    input wire ref_clk,
    output wire timing_clk_buf,
    output wire [255:0] status_out
);
    wire timing_unbuf;
    wire [255:0] timing_status;
    assign status_out = timing_status;
    IBUFDS timing_input (.I(timing_clk_p), .IB(timing_clk_n), .O(timing_unbuf));
    BUFG timing_buffer (.I(timing_unbuf), .O(timing_clk_buf));
    timing_frequency_monitor meter (.timing_clk(timing_clk_buf), .ref_clk(ref_clk),
                                    .status(timing_status));
    (* DONT_TOUCH = "TRUE" *) timing_measurement_vio timing_probe (
        .clk(ref_clk), .probe_in0(timing_status)
    );
endmodule

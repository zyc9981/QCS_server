// QCS_node_v3_test04: on-chip phase monitor and direct GTY PI code selection.
// GTY line rate: 25.78125 Gb/s, raw NRZ (encoder bypassed).
module qcs_server_v2_top (
    input wire init_clk_p, init_clk_n,
    input wire timing_clk_p, timing_clk_n,
    input wire gty_refclk_p, gty_refclk_n,
    input wire uart_rxd,
    output wire uart_txd,
    inout wire mgmt_scl, mgmt_sda,
    output wire mgmt_reset_gate,
    output wire j17_clock_out,
    output wire j17_pulse_out,
    output wire gty_txp,
    output wire gty_txn
);
    wire init_raw, init_clk, timing_raw, timing_clk;
    IBUFDS init_input (.I(init_clk_p), .IB(init_clk_n), .O(init_raw));
    BUFG init_global (.I(init_raw), .O(init_clk));
    IBUFDS timing_input (.I(timing_clk_p), .IB(timing_clk_n), .O(timing_raw));
    BUFG timing_global (.I(timing_raw), .O(timing_clk));

    wire [1:0] bus_raw, bus_release;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg [1:0] bus_meta=2'b11, bus_sync=2'b11;
    always @(posedge init_clk) begin bus_meta<=bus_raw; bus_sync<=bus_meta; end
    IOBUF scl_buffer (.I(1'b0),.T(bus_release[0]),.O(bus_raw[0]),.IO(mgmt_scl));
    IOBUF sda_buffer (.I(1'b0),.T(bus_release[1]),.O(bus_raw[1]),.IO(mgmt_sda));
    assign mgmt_reset_gate=1'b0;
    // Port 1 is selected by pulling its active-low ModSelL low. Keep the
    // optical module out of reset and out of low-power mode for diagnostics.
    wire [1:0] qsfp1_control_state=2'b00;
    wire qsfp1_select_unused;

    // Existing v1 management / Si5341 path. UART opcode 0x04 is added as a
    // separate, non-I2C command for the raw GTY pattern.
    wire [95:0] vio_command, uart_command, selected_command;
    wire [31:0] i2c_status, uart_status, vio_status;
    wire [31:0] node_id=32'h4e4f4432;
    wire unused_stop, uart_owner;
    wire pattern_update, pattern_applied;
    wire pattern_config_done;
    wire [15:0] pattern_n_low, pattern_n_high;
    i2c_command_arbiter command_arbiter (
        .clk(init_clk),.uart_owner(uart_owner),.uart_command(uart_command),
        .vio_command(vio_command),.engine_status(i2c_status),
        .engine_command(selected_command),.uart_status(uart_status),.vio_status(vio_status));
    burst_i2c #(.QUARTER_TICKS(200),.STRETCH_TICKS(2000000)) i2c_engine (
        .clk(init_clk),.command(selected_command),.bus_in(bus_sync),
        .bus_release(bus_release),.status(i2c_status),.write_stop_ok(unused_stop));
    node_mgmt_vio management_probe (.clk(init_clk),.probe_in0(vio_status),
        .probe_in1(node_id),.probe_out0(vio_command));

    reg [20:0] start_count=0;
    reg gty_startup_reset=1'b1;
    always @(posedge init_clk) begin
        if (start_count < 21'd2000000) begin
            start_count <= start_count + 1'b1;
            gty_startup_reset <= 1'b1;
        end else begin
            gty_startup_reset <= 1'b0;
        end
    end

    wire tx_userclk2;
    wire tx_userclk_active;
    wire tx_done;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg tx_done_meta=1'b0;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg tx_done_sync=1'b0;
    always @(posedge init_clk) begin
        tx_done_meta <= tx_done;
        tx_done_sync <= tx_done_meta;
    end
    wire phase_update;
    wire signed [7:0] phase_step;
    wire phase_ready, absolute_phase_ready, phase_absolute;
    wire phase_applied;
    wire phase_error;
    uart_clock_control_v3_test04 #(.CLK_HZ(200000000),.BAUD(921600)) uart_control (
        .clk(init_clk),.uart_rxd(uart_rxd),.uart_txd(uart_txd),
        .i2c_command(uart_command),.i2c_status(uart_status),.i2c_owner(uart_owner),
        .pattern_update(pattern_update),.pattern_n_low(pattern_n_low),
        .pattern_n_high(pattern_n_high),.pattern_ready(tx_done_sync),
        .pattern_applied(pattern_applied),.phase_ready(phase_ready),
        .absolute_phase_ready(absolute_phase_ready), .phase_absolute(phase_absolute),
        .phase_applied(phase_applied),.phase_error(phase_error),
        .phase_update(phase_update),
        .phase_step(phase_step));

    // U41 OUT9 is routed to GTY230 REFCLK1. FMC-A DP0 C2M is GTY230 lane 2,
    // corresponding to GTYE4_CHANNEL_X1Y46 in this device/package.
    wire gty_refclk, gty_refclk_div2, gty_refclk_monitor_clk;
    IBUFDS_GTE4 #(.REFCLK_EN_TX_PATH(1'b0),.REFCLK_HROW_CK_SEL(2'b01),
                  .REFCLK_ICNTL_RX(2'b00)) gty_refclk_buffer (
        .I(gty_refclk_p),.IB(gty_refclk_n),.CEB(1'b0),.O(gty_refclk),
        .ODIV2(gty_refclk_div2));

    // Monitor the divided reference in a fabric clock domain. A heartbeat is
    // transferred into init_clk, where the watchdog can report a stopped
    // reference even if the GTY user clock has stalled.
    BUFG_GT refclk_monitor_buffer (
        .I(gty_refclk_div2),.CE(1'b1),.CEMASK(1'b0),.CLR(1'b0),
        .CLRMASK(1'b0),.DIV(3'b000),.O(gty_refclk_monitor_clk));
    reg refclk1_active=1'b0, tx_userclk2_active=1'b0;
    reg [15:0] refclk_heartbeat_count=16'd0;
    reg refclk_heartbeat=1'b0;
    always @(posedge gty_refclk_monitor_clk) begin
        if (&refclk_heartbeat_count) begin
            refclk_heartbeat_count <= 16'd0;
            refclk_heartbeat <= ~refclk_heartbeat;
        end else begin
            refclk_heartbeat_count <= refclk_heartbeat_count + 1'b1;
        end
    end

    // Count ODIV2 rising edges in the 200 MHz management domain. ODIV2 is
    // half the differential reference frequency; a one-second gate makes
    // twice the count an integer-Hz estimate of the clock at P11/P10.
    reg refclk_odiv2_toggle=1'b0;
    always @(posedge gty_refclk_monitor_clk)
        refclk_odiv2_toggle <= ~refclk_odiv2_toggle;

    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg refclk_odiv2_toggle_meta=1'b0;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg refclk_odiv2_toggle_sync=1'b0;
    reg refclk_odiv2_toggle_previous=1'b0;
    wire refclk_odiv2_edge_seen = refclk_odiv2_toggle_sync ^ refclk_odiv2_toggle_previous;
    localparam [27:0] REFCLK_MEASUREMENT_CYCLES = 28'd200000000; // 1 s at 200 MHz.
    reg [27:0] refclk_measurement_cycles=28'd0;
    reg [31:0] refclk_odiv2_edges=32'd0;
    reg [31:0] refclk1_frequency_hz=32'd0;
    always @(posedge init_clk) begin
        refclk_odiv2_toggle_meta <= refclk_odiv2_toggle;
        refclk_odiv2_toggle_sync <= refclk_odiv2_toggle_meta;
        refclk_odiv2_toggle_previous <= refclk_odiv2_toggle_sync;

        // The existing REFCLK heartbeat watchdog asserts this false after
        // at most 100 ms without input edges. Clear the displayed frequency
        // immediately then, instead of leaving the last measurement latched.
        if (!refclk1_active) begin
            refclk_measurement_cycles <= 28'd0;
            refclk_odiv2_edges <= 32'd0;
            refclk1_frequency_hz <= 32'd0;
        end else if (refclk_measurement_cycles == REFCLK_MEASUREMENT_CYCLES-1'b1) begin
            refclk1_frequency_hz <= (refclk_odiv2_edges + refclk_odiv2_edge_seen) << 1;
            refclk_measurement_cycles <= 28'd0;
            refclk_odiv2_edges <= 32'd0;
        end else begin
            refclk_measurement_cycles <= refclk_measurement_cycles + 1'b1;
            if (refclk_odiv2_edge_seen)
                refclk_odiv2_edges <= refclk_odiv2_edges + 1'b1;
        end
    end

    wire [127:0] tx_pattern_data;
    wire [15:0] active_n_low, active_n_high;
    wire [1:0] pattern_req_sync;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg [1:0] req_sync=2'b00;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg [1:0] ack_sync=2'b00;
    reg pattern_req_toggle=1'b0;
    reg pattern_pending=1'b0;
    reg pattern_applied_reg=1'b0;
    reg [15:0] pattern_hold_low=16'd1, pattern_hold_high=16'd1;
    reg [15:0] tx_config_low=16'd1, tx_config_high=16'd1;
    reg tx_config_valid=1'b0;
    reg tx_config_inflight=1'b0;
    reg tx_ack_toggle=1'b0;

    // Handshake holds the multibit pattern stable while the request toggle
    // crosses into the GTY user-clock domain.
    always @(posedge init_clk) begin
        ack_sync <= {ack_sync[0],tx_ack_toggle};
        pattern_applied_reg <= 1'b0;
        if (pattern_update && !pattern_pending) begin
            pattern_hold_low <= pattern_n_low;
            pattern_hold_high <= pattern_n_high;
            pattern_req_toggle <= ~pattern_req_toggle;
            pattern_pending <= 1'b1;
        end
        if (pattern_pending && ack_sync[1] == pattern_req_toggle) begin
            pattern_pending <= 1'b0;
            pattern_applied_reg <= 1'b1;
        end
    end
    assign pattern_applied = pattern_applied_reg;

    always @(posedge tx_userclk2) begin
        req_sync <= {req_sync[0],pattern_req_toggle};
        tx_config_valid <= 1'b0;
        if (!tx_done) begin
            tx_ack_toggle <= 1'b0;
            tx_config_inflight <= 1'b0;
            tx_config_low <= 16'd1;
            tx_config_high <= 16'd1;
            tx_config_valid <= 1'b0;
        end else begin
            if (tx_config_inflight && pattern_config_done) begin
                tx_ack_toggle <= req_sync[1];
                tx_config_inflight <= 1'b0;
            end
            if (!tx_config_inflight && req_sync[1] != tx_ack_toggle) begin
                tx_config_low <= pattern_hold_low;
                tx_config_high <= pattern_hold_high;
                tx_config_valid <= 1'b1;
                tx_config_inflight <= 1'b1;
            end
        end
    end

    raw_pattern_word #(.DATA_WIDTH(128),.COUNT_WIDTH(16)) pattern_source (
        .clk(tx_userclk2),.rst(!tx_done),.config_valid(tx_config_valid),
        .config_n_low(tx_config_low),.config_n_high(tx_config_high),
        .config_done(pattern_config_done),
        .tx_data(tx_pattern_data),.active_n_low(active_n_low),
        .active_n_high(active_n_high));

    reg phase_req_toggle=0;
    wire phase_ack_toggle;
    wire phase_error_toggle;
    wire [4:0] phase_stepsize;
    wire phase_enable;
    reg signed [7:0] phase_hold=0;
    reg phase_pending=0;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg [1:0] phase_ack_sync=0;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg [1:0] phase_error_sync=0;
    reg phase_error_seen=0;
    reg phase_error_reg=0;
    reg phase_applied_reg=0;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg [1:0] tx_active_sync=0;
    wire direct_override_request;
    wire [7:0] vio_direct_command;
    reg [7:0] direct_command = 0;
    reg vio_direct_ack = 0;
    reg direct_pending = 0;
    reg direct_from_uart = 0;
    reg direct_uart_done = 0;
    reg direct_uart_error = 0;
    wire [11:0] direct_status;
    // Give Hardware Manager one contiguous status bus.
    (* KEEP = "TRUE" *) reg [11:0] direct_status_snapshot = 12'b0;
    always @(posedge init_clk)
        direct_status_snapshot <= {direct_status[11:2],
                                   direct_status[1] || direct_pending, vio_direct_ack};
    (* ASYNC_REG = "TRUE" *) reg [1:0] direct_override_tx = 2'b0;
    (* ASYNC_REG = "TRUE" *) reg [1:0] direct_override_return = 2'b0;
    always @(posedge tx_userclk2)
        direct_override_tx <= {direct_override_tx[0],direct_override_request};
    always @(posedge init_clk)
        direct_override_return <= {direct_override_return[0],direct_override_tx[1]};

    // Give an arriving UART relative request priority over mode entry.
    wire relative_slot_ready = !phase_pending && !direct_override_request &&
                               tx_active_sync[1];
    assign absolute_phase_ready = !phase_pending && !direct_pending &&
                                  !direct_status[2] && tx_active_sync[1];
    assign phase_ready = relative_slot_ready && !direct_pending &&
                         vio_direct_command[7] == vio_direct_ack;

    // Serialize VIO and UART through the same DRP controller. An arriving
    // UART request takes priority. A pending VIO toggle is serviced afterward.
    always @(posedge init_clk) begin
        direct_uart_done <= 0;
        direct_uart_error <= 0;
        if (direct_pending) begin
            if (direct_status[0] == direct_command[7]) begin
                direct_pending <= 0;
                if (direct_from_uart) begin
                    direct_uart_done <= 1;
                    direct_uart_error <= direct_status[2] || !direct_status[4];
                end else vio_direct_ack <= ~vio_direct_ack;
            end
        end else if (phase_update && phase_absolute && absolute_phase_ready) begin
            direct_command <= {~direct_status[0], phase_step[6:0]};
            direct_from_uart <= 1;
            direct_pending <= 1;
        end else if (!phase_update && absolute_phase_ready &&
                     vio_direct_command[7] != vio_direct_ack) begin
            direct_command <= {~direct_status[0], vio_direct_command[6:0]};
            direct_from_uart <= 0;
            direct_pending <= 1;
        end
    end
    wire [9:0] pi_drp_addr;
    wire [15:0] pi_drp_di, pi_drp_do;
    wire pi_drp_en, pi_drp_we, pi_drp_rdy;
    node_pi_direct_vio pi_direct_probe (
        .clk(init_clk), .probe_in0(direct_status_snapshot), .probe_out0(vio_direct_command));
    txpi_direct_code direct_pi (
        .clk(init_clk), .tx_ready(tx_active_sync[1]),
        .relative_busy(phase_pending || phase_update),
        .override_active(direct_override_return[1]), .command(direct_command),
        .status(direct_status), .override_request(direct_override_request),
        .drp_addr(pi_drp_addr), .drp_en(pi_drp_en), .drp_we(pi_drp_we),
        .drp_di(pi_drp_di), .drp_do(pi_drp_do), .drp_rdy(pi_drp_rdy));
    assign phase_applied = phase_applied_reg || direct_uart_done;
    assign phase_error = phase_error_reg || direct_uart_error;
    always @(posedge init_clk) begin
        phase_ack_sync <= {phase_ack_sync[0],phase_ack_toggle};
        tx_active_sync <= {tx_active_sync[0],tx_done};
        phase_error_sync <= {phase_error_sync[0],phase_error_toggle};
        phase_applied_reg <= 0;
        phase_error_reg <= 0;
        if (phase_update && !phase_absolute && relative_slot_ready) begin
            phase_hold <= phase_step;
            phase_req_toggle <= ~phase_req_toggle;
            phase_pending <= 1;
        end
        if (phase_pending && phase_ack_sync[1] == phase_req_toggle) begin
            phase_pending <= 0;
            phase_applied_reg <= 1;
            phase_error_reg <= phase_error_sync[1] != phase_error_seen;
            phase_error_seen <= phase_error_sync[1];
        end
    end
    txpi_phase_stepper phase_stepper (
        .clk(tx_userclk2), .tx_ready(tx_done),
        .request_toggle(phase_req_toggle), .phase_delta(phase_hold),
        .ack_toggle(phase_ack_toggle), .error_toggle(phase_error_toggle),
        .step_size(phase_stepsize), .enable(phase_enable));
    wire [0:0] qpll1_lock;
    qcs_raw_gty_tx_diag raw_transmitter (
        .gtwiz_userclk_tx_reset_in(gty_startup_reset),
        .gtwiz_userclk_tx_srcclk_out(),
        .gtwiz_userclk_tx_usrclk_out(),
        .gtwiz_userclk_tx_usrclk2_out(tx_userclk2),
        .gtwiz_userclk_tx_active_out(tx_userclk_active),
        .gtwiz_userclk_rx_active_in(1'b0),
        .gtwiz_reset_clk_freerun_in(init_clk),
        .gtwiz_reset_all_in(gty_startup_reset),
        .gtwiz_reset_tx_pll_and_datapath_in(1'b0),
        .gtwiz_reset_tx_datapath_in(1'b0),
        .gtwiz_reset_rx_pll_and_datapath_in(1'b0),
        .gtwiz_reset_rx_datapath_in(1'b0),
        .gtwiz_reset_rx_cdr_stable_out(),
        .gtwiz_reset_tx_done_out(tx_done),
        .gtwiz_reset_rx_done_out(),
        .txpippmen_in(phase_enable && !direct_override_tx[1]),
        .txpippmovrden_in(direct_override_tx[1]),
        .drpclk_in(init_clk), .drpaddr_in(pi_drp_addr),
        .drpen_in(pi_drp_en), .drpwe_in(pi_drp_we), .drpdi_in(pi_drp_di),
        .drpdo_out(pi_drp_do), .drprdy_out(pi_drp_rdy),
        .txpippmpd_in(1'b0),.txpippmsel_in(1'b1),
        .txpippmstepsize_in(phase_stepsize),
        .gtwiz_userdata_tx_in(tx_pattern_data),
        .gtwiz_userdata_rx_out(),
        // GTREFCLK01 is the QPLL1 input; the physical clock is REFCLK0.
        .gtrefclk00_in(1'b0),.gtrefclk01_in(gty_refclk),
        .qpll0outclk_out(),.qpll0outrefclk_out(),.qpll1lock_out(qpll1_lock),
        .qpll1outclk_out(),.qpll1outrefclk_out(),
        .gtyrxn_in(1'b0),.gtyrxp_in(1'b0),
        .rxusrclk_in(1'b0),.rxusrclk2_in(1'b0),
        .gtpowergood_out(),.gtytxn_out(gty_txn),.gtytxp_out(gty_txp),
        .rxoutclk_out(),.rxpmaresetdone_out(),.txpmaresetdone_out());

    // Heartbeat on TXUSRCLK2 lets the management domain detect a stalled TX
    // clock, rather than relying on a status bit clocked by that same domain.
    reg [15:0] txclk_heartbeat_count=16'd0;
    reg txclk_heartbeat=1'b0;
    always @(posedge tx_userclk2) begin
        if (&txclk_heartbeat_count) begin
            txclk_heartbeat_count <= 16'd0;
            txclk_heartbeat <= ~txclk_heartbeat;
        end else begin
            txclk_heartbeat_count <= txclk_heartbeat_count + 1'b1;
        end
    end

    // All VIO-visible state is in the 200 MHz management-clock domain.
    // The two heartbeat watchdogs go low if their source clocks stop.
    localparam [24:0] HEARTBEAT_TIMEOUT_CYCLES = 25'd20000000; // 100 ms at 200 MHz.
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg refclk_hb_meta=1'b0;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg refclk_hb_sync=1'b0;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg txclk_hb_meta=1'b0;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg txclk_hb_sync=1'b0;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg qpll1_lock_meta=1'b0;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg qpll1_lock_sync=1'b0;
    reg refclk_hb_previous=1'b0, txclk_hb_previous=1'b0;
    reg [24:0] refclk_hb_watchdog=25'd0, txclk_hb_watchdog=25'd0;

    always @(posedge init_clk) begin
        refclk_hb_meta <= refclk_heartbeat;
        refclk_hb_sync <= refclk_hb_meta;
        txclk_hb_meta <= txclk_heartbeat;
        txclk_hb_sync <= txclk_hb_meta;
        qpll1_lock_meta <= qpll1_lock[0];
        qpll1_lock_sync <= qpll1_lock_meta;

        if (refclk_hb_sync != refclk_hb_previous) begin
            refclk_hb_previous <= refclk_hb_sync;
            refclk_hb_watchdog <= 25'd0;
            refclk1_active <= 1'b1;
        end else if (refclk_hb_watchdog == HEARTBEAT_TIMEOUT_CYCLES-1'b1) begin
            refclk_hb_watchdog <= HEARTBEAT_TIMEOUT_CYCLES;
            refclk1_active <= 1'b0;
        end else if (refclk_hb_watchdog < HEARTBEAT_TIMEOUT_CYCLES) begin
            refclk_hb_watchdog <= refclk_hb_watchdog + 1'b1;
        end

        if (txclk_hb_sync != txclk_hb_previous) begin
            txclk_hb_previous <= txclk_hb_sync;
            txclk_hb_watchdog <= 25'd0;
            tx_userclk2_active <= 1'b1;
        end else if (txclk_hb_watchdog == HEARTBEAT_TIMEOUT_CYCLES-1'b1) begin
            txclk_hb_watchdog <= HEARTBEAT_TIMEOUT_CYCLES;
            tx_userclk2_active <= 1'b0;
        end else if (txclk_hb_watchdog < HEARTBEAT_TIMEOUT_CYCLES) begin
            txclk_hb_watchdog <= txclk_hb_watchdog + 1'b1;
        end
    end

    node_gty_diag_vio diagnostic_probe (
        .clk(init_clk),
        .probe_in0(refclk1_active),
        .probe_in1(qpll1_lock_sync),
        .probe_in2(tx_userclk2_active),
        .probe_in3(tx_done_sync),
        .probe_in4(refclk1_frequency_hz),
        .probe_in5(qsfp1_control_state),
        .probe_out0(qsfp1_select_unused));

    // TCSPC marker: 1 TXUSRCLK2-wide pulse every 2048 TX parallel words.
    // Both data and marker share the GT-derived clock and the same reset origin.
    localparam integer TRIGGER_DIV = 2048;
    reg [10:0] trigger_count=0;
    reg trigger_reg=1'b0;
    always @(posedge tx_userclk2) begin
        if (!tx_done || pattern_config_done) begin
            trigger_count <= 0;
            trigger_reg <= 1'b0;
        end else if (trigger_count == TRIGGER_DIV-1) begin
            trigger_count <= 0;
            trigger_reg <= 1'b1;
        end else begin
            trigger_count <= trigger_count + 1'b1;
            trigger_reg <= 1'b0;
        end
    end

    // Preserve the v1 U24-derived J17 pin-1 clock output.
    wire j17_ddr;
    ODDRE1 #(.IS_C_INVERTED(1'b0),.IS_D1_INVERTED(1'b0),
             .IS_D2_INVERTED(1'b0),.SRVAL(1'b0)) forward_clock (
        .Q(j17_ddr),.C(timing_clk),.D1(1'b1),.D2(1'b0),.SR(1'b0));
    OBUF j17_clock_buffer (.I(j17_ddr),.O(j17_clock_out));
    wire [255:0] timing_status;
    server_pulse_output pulse_output (.timing_clk(timing_clk), .mgmt_clk(init_clk),
        .timing_status(timing_status), .pulse_out(j17_pulse_out));

    timing_frequency_monitor meter (.timing_clk(timing_clk),.ref_clk(init_clk),
                                    .status(timing_status));
    node_timing_vio timing_probe (.clk(init_clk),.probe_in0(timing_status));
    txpi_phase_monitor phase_monitor (
        .mgmt_clk(init_clk), .ref_clk(gty_refclk_monitor_clk),
        .measured_clk(tx_userclk2));
endmodule

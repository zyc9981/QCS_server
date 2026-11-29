// Independent-RX optical burst link:
// PCIe H2C -> QSFP3 TX2 -> optical fiber -> QSFP4 RX2 -> PCIe C2H.
// Aurora is configured as complementary TX-only/RX-only simplex cores. The
// transmit path has no dependency on a reverse optical channel.
module hh_qsfp_top (
    input  wire sys_clk_p,
    input  wire sys_clk_n,
    input  wire sys_rst_n,
    input  wire pci_exp_rxp,
    input  wire pci_exp_rxn,
    output wire pci_exp_txp,
    output wire pci_exp_txn,
    input  wire timing_clk_p,
    input  wire timing_clk_n,
    input  wire init_clk_p,
    input  wire init_clk_n,
    input  wire qsfp3_refclk_p,
    input  wire qsfp3_refclk_n,
    input  wire qsfp4_refclk_p,
    input  wire qsfp4_refclk_n,
    output wire qsfp3_txp,
    output wire qsfp3_txn,
    input  wire qsfp4_rxp,
    input  wire qsfp4_rxn,
    output wire qsfp3_reset_n,
    output wire qsfp4_reset_n,
    output wire qsfp3_lpmode,
    output wire qsfp4_lpmode,
    inout  wire mgmt_scl,
    inout  wire mgmt_sda,
    output wire mgmt_reset_gate,
    output wire qsfp3_select_n,
    output wire qsfp4_select_n,
    output wire [2:0] status_led,
    output wire j17_clock_out,
    output wire j17_pulse_out
);
    wire sys_clk_gt, sys_clk;
    wire init_clk_unbuf, init_clk;
    IBUFDS_GTE4 pcie_clk_buf (
        .I(sys_clk_p), .IB(sys_clk_n), .CEB(1'b0),
        .O(sys_clk_gt), .ODIV2(sys_clk)
    );
    IBUFDS init_clk_ibuf (.I(init_clk_p), .IB(init_clk_n), .O(init_clk_unbuf));
    BUFG init_clk_buf (.I(init_clk_unbuf), .O(init_clk));

    // Keep the installed optical modules enabled. These pins match the
    // controls in the known-good IBERT design's FMC extension constraints.
    assign qsfp3_reset_n = 1'b1;
    assign qsfp4_reset_n = 1'b1;
    assign qsfp3_lpmode = 1'b0;
    assign qsfp4_lpmode = 1'b0;

    // Keep module management available in this normal streaming image so a
    // trial can disable/enable QSFP3 TX without replacing the FPGA design.
    wire [39:0] mgmt_command, mgmt_vio_command;
    wire [31:0] mgmt_status;
    wire [1:0] module_select_n, mgmt_release, mgmt_raw;
    wire write_stop_ok;
    assign {qsfp4_select_n, qsfp3_select_n} = module_select_n;
    assign mgmt_reset_gate = 1'b0;
    IOBUF scl_buffer (.I(1'b0), .T(mgmt_release[0]), .O(mgmt_raw[0]), .IO(mgmt_scl));
    IOBUF sda_buffer (.I(1'b0), .T(mgmt_release[1]), .O(mgmt_raw[1]), .IO(mgmt_sda));
    (* ASYNC_REG = "TRUE" *) reg [1:0] mgmt_meta = 2'b11, mgmt_sync = 2'b11;
    always @(posedge init_clk) begin
        mgmt_meta <= mgmt_raw;
        mgmt_sync <= mgmt_meta;
    end
    burst_i2c #(.QUARTER_TICKS(500), .STRETCH_TICKS(2000000)) i2c_engine (
        .clk(init_clk), .command(mgmt_command), .bus_in(mgmt_sync),
        .bus_release(mgmt_release), .status(mgmt_status), .write_stop_ok(write_stop_ok)
    );
    qsfp_mgmt_vio management_probe (
        .clk(init_clk), .probe_in0(mgmt_status),
        .probe_out0(mgmt_vio_command), .probe_out1(module_select_n)
    );

    // Time zero is the successful QSFP3 TX2-enable transaction STOP.
    // This signal controls ONLY the transmitter payload gate, never RX logic.
    wire disable_stop = write_stop_ok && module_select_n == 2'b10 &&
        mgmt_command[14:8] == 7'h50 && mgmt_command[7:0] == 8'd86 &&
        mgmt_command[39:32] == 8'h0F;
    wire enable_stop = write_stop_ok && module_select_n == 2'b10 &&
        mgmt_command[14:8] == 7'h50 && mgmt_command[7:0] == 8'd86 &&
        mgmt_command[39:32] == 8'h0D;

    wire axi_clk, axi_resetn, pcie_link_up;
    wire [63:0] h2c_data, c2h_data;
    wire [7:0] h2c_keep, c2h_keep;
    wire h2c_last, h2c_valid, h2c_ready;
    wire c2h_last, c2h_valid, c2h_ready;
    wire [31:0] pcie_awaddr, pcie_wdata, pcie_araddr, pcie_rdata;
    wire [3:0] pcie_wstrb;
    wire [1:0] pcie_bresp, pcie_rresp;
    wire pcie_awvalid, pcie_awready, pcie_wvalid, pcie_wready;
    wire pcie_bvalid, pcie_bready, pcie_arvalid, pcie_arready;
    wire pcie_rvalid, pcie_rready;
    wire [2:0] pcie_awprot, pcie_arprot;
    wire [31:0] pcie_clock_status;

    pcie_dma dma (
        .sys_clk(sys_clk), .sys_clk_gt(sys_clk_gt), .sys_rst_n(sys_rst_n),
        .user_lnk_up(pcie_link_up),
        .pci_exp_rxp(pci_exp_rxp), .pci_exp_rxn(pci_exp_rxn),
        .pci_exp_txp(pci_exp_txp), .pci_exp_txn(pci_exp_txn),
        .axi_aclk(axi_clk), .axi_aresetn(axi_resetn),
        .usr_irq_req(1'b0), .usr_irq_ack(), .msi_enable(), .msi_vector_width(),
        .cfg_mgmt_addr(19'b0), .cfg_mgmt_write(1'b0),
        .cfg_mgmt_write_data(32'b0), .cfg_mgmt_byte_enable(4'b0),
        .cfg_mgmt_read(1'b0), .cfg_mgmt_read_data(),
        .cfg_mgmt_read_write_done(),
        .m_axis_h2c_tdata_0(h2c_data), .m_axis_h2c_tkeep_0(h2c_keep),
        .m_axis_h2c_tlast_0(h2c_last), .m_axis_h2c_tvalid_0(h2c_valid),
        .m_axis_h2c_tready_0(h2c_ready),
        .s_axis_c2h_tdata_0(c2h_data), .s_axis_c2h_tkeep_0(c2h_keep),
        .s_axis_c2h_tlast_0(c2h_last), .s_axis_c2h_tvalid_0(c2h_valid),
        .s_axis_c2h_tready_0(c2h_ready),
        .m_axil_awaddr(pcie_awaddr), .m_axil_awprot(pcie_awprot),
        .m_axil_awvalid(pcie_awvalid), .m_axil_awready(pcie_awready),
        .m_axil_wdata(pcie_wdata), .m_axil_wstrb(pcie_wstrb),
        .m_axil_wvalid(pcie_wvalid), .m_axil_wready(pcie_wready),
        .m_axil_bvalid(pcie_bvalid), .m_axil_bresp(pcie_bresp),
        .m_axil_bready(pcie_bready), .m_axil_araddr(pcie_araddr),
        .m_axil_arprot(pcie_arprot), .m_axil_arvalid(pcie_arvalid),
        .m_axil_arready(pcie_arready), .m_axil_rdata(pcie_rdata),
        .m_axil_rresp(pcie_rresp), .m_axil_rvalid(pcie_rvalid),
        .m_axil_rready(pcie_rready)
    );

    pcie_i2c_bridge pcie_clock_control (
        .axi_clk(axi_clk), .axi_resetn(axi_resetn),
        .s_axi_awaddr(pcie_awaddr), .s_axi_awvalid(pcie_awvalid), .s_axi_awready(pcie_awready),
        .s_axi_wdata(pcie_wdata), .s_axi_wstrb(pcie_wstrb),
        .s_axi_wvalid(pcie_wvalid), .s_axi_wready(pcie_wready),
        .s_axi_bresp(pcie_bresp), .s_axi_bvalid(pcie_bvalid), .s_axi_bready(pcie_bready),
        .s_axi_araddr(pcie_araddr), .s_axi_arvalid(pcie_arvalid), .s_axi_arready(pcie_arready),
        .s_axi_rdata(pcie_rdata), .s_axi_rresp(pcie_rresp),
        .s_axi_rvalid(pcie_rvalid), .s_axi_rready(pcie_rready),
        .init_clk(init_clk), .init_resetn(sys_rst_n),
        .vio_command(mgmt_vio_command), .i2c_status(mgmt_status),
        .module_select_n(module_select_n),
        .i2c_command(mgmt_command), .host_status(pcie_clock_status)
    );

    // Release both simplex endpoints after configuration settles.
    reg [15:0] startup_count = 16'b0;
    always @(posedge init_clk or negedge sys_rst_n) begin
        if (!sys_rst_n)
            startup_count <= 16'b0;
        else if (!(&startup_count))
            startup_count <= startup_count + 1'b1;
    end
    wire trial_reset, payload_gate_init, fifo_clear_init;
    wire core_reset = !(&startup_count); // no per-burst TX or RX reset
    wire [63:0] startup_config;
    wire [255:0] startup_status, startup_times, startup_metrics, burst_events;

    wire tx_clk, rx_clk;
    wire tx_channel_up, rx_channel_up;
    wire [15:0] rx_debug_status;
    wire [63:0] recovery_causes;
    wire [15:0] header_sync_limit;
    wire [31:0] local_retry_period;
    local_retry_vio local_retry_probe (.clk(init_clk),.probe_out0(local_retry_period));
    (* ASYNC_REG="TRUE" *) reg [15:0] header_limit_meta=16'd60000;
    (* ASYNC_REG="TRUE" *) reg [15:0] header_sync_limit_effective=16'd60000;
    always @(posedge rx_clk) begin
        header_limit_meta<=header_sync_limit;
        header_sync_limit_effective<=header_limit_meta;
    end
    sync_limit_vio sync_limit_probe (.clk(init_clk),.probe_in0(header_sync_limit_effective),
        .probe_out0(header_sync_limit));
    wire rx_debug_usrclk_toggle;
    wire tx_hard_err, tx_soft_err, rx_hard_err, rx_soft_err;
    wire [0:0] tx_lane_up, rx_lane_up;
    wire [0:0] txp_vec;
    wire [0:0] txn_vec;
    wire [0:63] tx_data_aurora, rx_data_aurora;
    wire [0:7] tx_keep_aurora, rx_keep_aurora;
    wire tx_last_aurora, tx_valid_aurora, tx_ready_aurora;
    wire rx_last_aurora, rx_valid_aurora;
    wire tx_full, tx_empty, tx_wbusy, tx_rbusy;
    wire rx_full, rx_empty, rx_wbusy, rx_rbusy, rx_overflow;
    wire [72:0] tx_fifo_dout, rx_fifo_dout;

    // Preload while the payload gate is closed, before the trial reset.
    // Neither H2C acceptance nor the TX gate depends on remote RX readiness.
    assign h2c_ready = axi_resetn && !fifo_clear_axi[2] && !tx_full && !tx_wbusy;
    assign {tx_last_aurora, tx_keep_aurora, tx_data_aurora} = tx_fifo_dout;
    assign tx_valid_aurora = !tx_empty && !tx_rbusy && tx_channel_up && payload_gate_tx[2];

    qsfp3_tx optical_tx (
        .s_axi_tx_tdata(tx_data_aurora), .s_axi_tx_tlast(tx_last_aurora),
        .s_axi_tx_tkeep(tx_keep_aurora), .s_axi_tx_tvalid(tx_valid_aurora),
        .s_axi_tx_tready(tx_ready_aurora),
        .txp(txp_vec), .txn(txn_vec),
        .gt_refclk1_p(qsfp3_refclk_p), .gt_refclk1_n(qsfp3_refclk_n),
        .gt_refclk1_out(), .tx_hard_err(tx_hard_err), .tx_soft_err(tx_soft_err),
        .tx_channel_up(tx_channel_up), .tx_lane_up(tx_lane_up),
        .user_clk_out(tx_clk), .mmcm_not_locked_out(), .reset2fg(),
        .sync_clk_out(), .reset_pb(core_reset), .gt_rxcdrovrden_in(1'b0),
        .power_down(1'b0), .pma_init(core_reset), .gt_pll_lock(),
        .gt0_drpaddr(10'b0), .gt0_drpdi(16'b0), .gt0_drpdo(), .gt0_drprdy(),
        .gt0_drpen(1'b0), .gt0_drpwe(1'b0), .init_clk(init_clk),
        .link_reset_out(), .gt_powergood(),
        .gt_qpllclk_quad1_out(), .gt_qpllrefclk_quad1_out(),
        .gt_qplllock_quad1_out(), .gt_qpllrefclklost_quad1_out(),
        .sys_reset_out(), .gt_reset_out(), .tx_out_clk()
    );
    assign qsfp3_txp = txp_vec[0];
    assign qsfp3_txn = txn_vec[0];

    qsfp4_rx optical_rx (
        .rx_debug_status(rx_debug_status), .recovery_causes(recovery_causes),
        .header_count_limit(header_sync_limit_effective), .local_retry_period(local_retry_period),
        .rx_debug_usrclk_toggle(rx_debug_usrclk_toggle),
        .m_axi_rx_tdata(rx_data_aurora), .m_axi_rx_tlast(rx_last_aurora),
        .m_axi_rx_tkeep(rx_keep_aurora), .m_axi_rx_tvalid(rx_valid_aurora),
        .rxp({qsfp4_rxp}), .rxn({qsfp4_rxn}),
        .gt_refclk1_p(qsfp4_refclk_p), .gt_refclk1_n(qsfp4_refclk_n),
        .gt_refclk1_out(), .rx_hard_err(rx_hard_err), .rx_soft_err(rx_soft_err),
        .rx_channel_up(rx_channel_up), .rx_lane_up(rx_lane_up),
        .user_clk_out(rx_clk), .mmcm_not_locked_out(), .reset2fc(),
        .reset_pb(core_reset), .gt_rxcdrovrden_in(1'b0), .power_down(1'b0),
        .pma_init(core_reset), .gt_pll_lock(),
        .gt0_drpaddr(10'b0), .gt0_drpdi(16'b0), .gt0_drpdo(), .gt0_drprdy(),
        .gt0_drpen(1'b0), .gt0_drpwe(1'b0), .init_clk(init_clk),
        .link_reset_out(), .gt_powergood(),
        .gt_qpllclk_quad1_out(), .gt_qpllrefclk_quad1_out(),
        .gt_qplllock_quad1_out(), .gt_qpllrefclklost_quad1_out(),
        .sys_reset_out(), .gt_reset_out(), .tx_out_clk()
    );

    // XDMA stream width is 64 bits plus the 8-bit byte-keep and last marker.
    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE("block"), .FIFO_WRITE_DEPTH(16384),
        .WRITE_DATA_WIDTH(73), .READ_DATA_WIDTH(73), .READ_MODE("fwft"),
        .FIFO_READ_LATENCY(0), .CDC_SYNC_STAGES(2), .DOUT_RESET_VALUE("0"),
        .ECC_MODE("no_ecc"), .FULL_RESET_VALUE(0), .PROG_EMPTY_THRESH(10),
        .PROG_FULL_THRESH(16374), .RD_DATA_COUNT_WIDTH(15),
        .WR_DATA_COUNT_WIDTH(15), .WAKEUP_TIME(0)
    ) h2c_fifo (
        .rst(!axi_resetn || fifo_clear_axi[2]), .wr_clk(axi_clk),
        .wr_en(h2c_valid && h2c_ready), .din({h2c_last, h2c_keep, h2c_data}),
        .full(tx_full), .wr_rst_busy(tx_wbusy), .rd_clk(tx_clk),
        .rd_en(tx_valid_aurora && tx_ready_aurora), .dout(tx_fifo_dout),
        .empty(tx_empty), .rd_rst_busy(tx_rbusy), .sleep(1'b0),
        .injectsbiterr(1'b0), .injectdbiterr(1'b0)
    );

    assign {c2h_last, c2h_keep, c2h_data} = rx_fifo_dout;
    assign c2h_valid = !rx_empty && !rx_rbusy;
    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE("block"), .FIFO_WRITE_DEPTH(16384),
        .WRITE_DATA_WIDTH(73), .READ_DATA_WIDTH(73), .READ_MODE("fwft"),
        .FIFO_READ_LATENCY(0), .CDC_SYNC_STAGES(2), .DOUT_RESET_VALUE("0"),
        .ECC_MODE("no_ecc"), .FULL_RESET_VALUE(0), .PROG_EMPTY_THRESH(10),
        .PROG_FULL_THRESH(16374), .RD_DATA_COUNT_WIDTH(15),
        .WR_DATA_COUNT_WIDTH(15), .WAKEUP_TIME(0)
    ) c2h_fifo (
        .rst(!axi_reset_rx[2] || fifo_clear_rx[2]), .wr_clk(rx_clk),
        .wr_en(rx_valid_aurora && rx_channel_up && !rx_full && !rx_wbusy),
        .din({rx_last_aurora, rx_keep_aurora, rx_data_aurora}),
        .full(rx_full), .overflow(rx_overflow), .wr_rst_busy(rx_wbusy),
        .rd_clk(axi_clk), .rd_en(c2h_valid && c2h_ready), .dout(rx_fifo_dout),
        .empty(rx_empty), .rd_rst_busy(rx_rbusy), .sleep(1'b0),
        .injectsbiterr(1'b0), .injectdbiterr(1'b0)
    );

    reg overflow_sticky = 1'b0;
    always @(posedge rx_clk or negedge sys_rst_n) begin
        if (!sys_rst_n || fifo_clear_rx[2])
            overflow_sticky <= 1'b0;
        else if (rx_full || rx_overflow)
            overflow_sticky <= 1'b1;
    end

    // JTAG-readable snapshot of the one-way datapath. The source signals
    // span the PCIe, TX and RX clock domains, so synchronize the status bus
    // into init_clk before exposing it through VIO. Bit assignments are
    // documented in diagnostics/read_simplex_status.tcl.
    wire [15:0] diag_base = {
        tx_ready_aurora,   // [15]
        c2h_valid,         // [14]
        rx_valid_aurora,   // [13]
        rx_full,           // [12]
        tx_full,           // [11]
        pcie_link_up,      // [10]
        overflow_sticky,   // [9]
        rx_soft_err,       // [8]
        rx_hard_err,       // [7]
        tx_soft_err,       // [6]
        tx_hard_err,       // [5]
        rx_lane_up[0],     // [4]
        tx_lane_up[0],     // [3]
        rx_channel_up,     // [2]
        tx_channel_up,     // [1]
        core_reset         // [0]
    };
    wire [32:0] diag_async = {rx_debug_usrclk_toggle, rx_debug_status, diag_base};
    (* ASYNC_REG = "TRUE" *) reg [32:0] diag_sync1 = 33'b0;
    (* ASYNC_REG = "TRUE" *) reg [32:0] diag_sync2 = 33'b0;
    always @(posedge init_clk) begin
        diag_sync1 <= diag_async;
        diag_sync2 <= diag_sync1;
    end

    // All control CDC is local; RX status is supplied only as diagnostics.
    (* ASYNC_REG="TRUE" *) reg [2:0] fifo_clear_axi=0, fifo_clear_tx=0, fifo_clear_rx=0;
    (* ASYNC_REG="TRUE" *) reg [2:0] axi_reset_rx=0, payload_gate_tx=0;
    (* ASYNC_REG="TRUE" *) reg [2:0] tx_trial_reset=7, rx_trial_reset=7;
    always @(posedge axi_clk) fifo_clear_axi <= {fifo_clear_axi[1:0],fifo_clear_init};
    always @(posedge tx_clk) begin
        fifo_clear_tx <= {fifo_clear_tx[1:0],fifo_clear_init};
        payload_gate_tx <= {payload_gate_tx[1:0],payload_gate_init};
    end
    always @(posedge rx_clk) begin
        fifo_clear_rx <= {fifo_clear_rx[1:0],fifo_clear_init};
        axi_reset_rx <= {axi_reset_rx[1:0],axi_resetn};
    end
    always @(posedge tx_clk or posedge core_reset)
        if (core_reset) tx_trial_reset <= 7;
        else tx_trial_reset <= {tx_trial_reset[1:0],1'b0};
    always @(posedge rx_clk or posedge core_reset)
        if (core_reset) rx_trial_reset <= 7;
        else rx_trial_reset <= {rx_trial_reset[1:0],1'b0};
    reg [31:0] queued_words=0, sent_words=0, sent_packets=0, received_words=0, received_packets=0;
    reg preloaded=0, tx_first=0, rx_first=0;
    always @(posedge axi_clk) begin
        if (!axi_resetn || fifo_clear_axi[2]) begin
            queued_words <= 0;
            preloaded <= 0;
        end else if (h2c_valid && h2c_ready) begin
            queued_words <= queued_words + 1'b1;
            if (h2c_last) preloaded <= 1;
        end
    end
    always @(posedge tx_clk) begin
        if (tx_trial_reset[2] || fifo_clear_tx[2]) begin
            sent_words <= 0; sent_packets <= 0; tx_first <= 0;
        end else if (tx_valid_aurora && tx_ready_aurora) begin
            sent_words <= sent_words + 1'b1;
            if (tx_last_aurora) sent_packets <= sent_packets + 1'b1;
            tx_first <= 1;
        end
    end
    always @(posedge rx_clk) begin
        if (rx_trial_reset[2] || fifo_clear_rx[2]) begin
            received_words <= 0; received_packets <= 0; rx_first <= 0;
        end else if (rx_valid_aurora && rx_channel_up && !rx_full && !rx_wbusy) begin
            received_words <= received_words + 1'b1;
            if (rx_last_aurora) received_packets <= received_packets + 1'b1;
            rx_first <= 1;
        end
    end
    (* ASYNC_REG="TRUE" *) reg [2:0] preloaded_sync=0, tx_first_sync=0, rx_first_sync=0;
    // Counter buses are inspected only when stable (preload or completed transfer).
    (* ASYNC_REG="TRUE" *) reg [159:0] counts_sync1=0, counts_sync2=0;
    (* ASYNC_REG="TRUE" *) reg [7:0] fifo_sync1=0, fifo_sync2=0;
    always @(posedge init_clk) begin
        preloaded_sync <= {preloaded_sync[1:0],preloaded};
        tx_first_sync <= {tx_first_sync[1:0],tx_first};
        rx_first_sync <= {rx_first_sync[1:0],rx_first};
        counts_sync1 <= {received_packets,received_words,sent_packets,sent_words,queued_words};
        counts_sync2 <= counts_sync1;
        fifo_sync1 <= {rx_empty,tx_empty,rx_wbusy,rx_rbusy,tx_wbusy,tx_rbusy,axi_resetn,core_reset};
        fifo_sync2 <= fifo_sync1;
    end
    simplex_startup_control startup_controller (
        .clk(init_clk), .config_word(startup_config), .enable_stop(enable_stop),
        .preloaded(preloaded_sync[2]), .queued_words(counts_sync2[31:0]),
        .diag(diag_sync2), .tx_first(tx_first_sync[2]), .rx_first(rx_first_sync[2]),
        .tx_words(counts_sync2[63:32]), .tx_packets(counts_sync2[95:64]),
        .rx_words(counts_sync2[127:96]), .rx_packets(counts_sync2[159:128]),
        .fifo_status(fifo_sync2), .gate_tx(payload_gate_tx[2]),
        .trial_reset(trial_reset), .payload_gate(payload_gate_init), .fifo_clear(fifo_clear_init),
        .status(startup_status), .times(startup_times), .metrics(startup_metrics), .events(burst_events)
    );
    startup_control_vio startup_probe (
        .clk(init_clk), .probe_in0(startup_status), .probe_in1(startup_times),
        .probe_in2(startup_metrics), .probe_out0(startup_config)
    );
    burst_events_vio events_probe (.clk(init_clk), .probe_in0(burst_events));
    // Read-only recovery recorder. Its outputs terminate at JTAG only.
    (* ASYNC_REG="TRUE" *) reg [63:0] causes_meta=0,causes_sync=0;
    reg trace_start_seen=0;
    always @(posedge init_clk) begin
        causes_meta<=recovery_causes; causes_sync<=causes_meta;
        trace_start_seen<=startup_config[32];
    end
    wire trace_arm=(startup_config[32]!=trace_start_seen) && !startup_config[33];
    wire [63:0] trace_control;
    wire [255:0] trace_status;
    wire [511:0] trace_data;
    wire [255:0] trace_data_low=trace_data[255:0],trace_data_high=trace_data[511:256];
    recovery_trace recorder (.clk(init_clk),.arm(trace_arm),.enable_stop(enable_stop),
        .disable_stop(disable_stop),.diag(diag_sync2[31:0]),.causes(causes_sync),
        .tx_first(tx_first_sync[2]),.rx_first(rx_first_sync[2]),.control(trace_control),
        .status(trace_status),.read_data(trace_data));
    recovery_trace_vio trace_probe (.clk(init_clk),.probe_in0(trace_status),
        .probe_in1(trace_data_low),.probe_in2(trace_data_high),.probe_out0(trace_control));
    assign status_led = {overflow_sticky,rx_channel_up,tx_channel_up};
    // Passive N1/OUT8 monitor; existing reference remains U31 init_clk.
    wire timing_clk_buf;
    wire [255:0] pulse_timing_status;
    timing_clock_diagnostic timing_diag (
        .timing_clk_p(timing_clk_p), .timing_clk_n(timing_clk_n),
        .ref_clk(init_clk), .timing_clk_buf(timing_clk_buf),
        .status_out(pulse_timing_status)
    );

    // Buffered clock forwarder for external frequency measurement. The
    // ODDR places transitions on both edges of the 20 MHz OUT9 clock; this
    // does not feed back into the controller or timing monitor.
    wire j17_clock_ddr;
    ODDRE1 #(
        .SIM_DEVICE("ULTRASCALE_PLUS"), .SRVAL(1'b0)
    ) j17_clock_forwarder (
        .Q(j17_clock_ddr), .C(timing_clk_buf),
        .D1(1'b1), .D2(1'b0), .SR(1'b0)
    );
    OBUF j17_clock_output_buffer (.I(j17_clock_ddr), .O(j17_clock_out));
    server_pulse_output pulse_output (
        .timing_clk(timing_clk_buf), .mgmt_clk(init_clk),
        .timing_status(pulse_timing_status), .pulse_out(j17_pulse_out)
    );
endmodule

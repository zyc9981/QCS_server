// PCIe-controlled server pattern transmitter, based on the node v3_test04
// raw GTY pattern and direct absolute PI-code control.
module qcs_server_v2_pcie_top (
    input wire sys_clk_p, input wire sys_clk_n, input wire sys_rst_n,
    input wire pci_exp_rxp, input wire pci_exp_rxn,
    output wire pci_exp_txp, output wire pci_exp_txn,
    input wire init_clk_p, input wire init_clk_n,
    input wire timing_clk_p, input wire timing_clk_n,
    input wire gty_refclk_p, input wire gty_refclk_n,
    inout wire mgmt_scl, inout wire mgmt_sda,
    output wire mgmt_reset_gate,
    output wire qsfp3_select_n, output wire qsfp4_select_n,
    output wire j17_clock_out, output wire j17_pulse_out,
    output wire gty_txp, output wire gty_txn
);
    wire sys_clk_gt, sys_clk;
    IBUFDS_GTE4 pcie_clk_buf (.I(sys_clk_p),.IB(sys_clk_n),.CEB(1'b0),
                               .O(sys_clk_gt),.ODIV2(sys_clk));
    wire init_raw, init_clk, timing_raw, timing_clk;
    IBUFDS init_input (.I(init_clk_p),.IB(init_clk_n),.O(init_raw));
    BUFG init_global (.I(init_raw),.O(init_clk));
    IBUFDS timing_input (.I(timing_clk_p),.IB(timing_clk_n),.O(timing_raw));
    BUFG timing_global (.I(timing_raw),.O(timing_clk));

    // The existing PCIe clock-control bridge expects the same U24 management
    // route selected by the commissioned server image. No QSFP Aurora cores
    // or optical datapaths are instantiated in this image.
    wire [1:0] module_select_n = 2'b10;
    assign {qsfp4_select_n,qsfp3_select_n} = module_select_n;
    assign mgmt_reset_gate = 1'b0;
    wire [1:0] mgmt_raw, mgmt_release;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg [1:0] mgmt_meta=2'b11, mgmt_sync=2'b11;
    always @(posedge init_clk) begin mgmt_meta<=mgmt_raw; mgmt_sync<=mgmt_meta; end
    IOBUF scl_buffer (.I(1'b0),.T(mgmt_release[0]),.O(mgmt_raw[0]),.IO(mgmt_scl));
    IOBUF sda_buffer (.I(1'b0),.T(mgmt_release[1]),.O(mgmt_raw[1]),.IO(mgmt_sda));
    wire [39:0] mgmt_command;
    wire [39:0] mgmt_vio_command = 40'b0;
    wire [31:0] mgmt_status, pcie_clock_status;
    wire mgmt_write_stop_unused;
    burst_i2c #(.QUARTER_TICKS(500),.STRETCH_TICKS(2000000)) i2c_engine (
        .clk(init_clk),.command(mgmt_command),.bus_in(mgmt_sync),
        .bus_release(mgmt_release),.status(mgmt_status),
        .write_stop_ok(mgmt_write_stop_unused));

    wire axi_clk, axi_resetn, pcie_link_up;
    wire [63:0] h2c_data;
    wire [7:0] h2c_keep;
    wire h2c_last, h2c_valid, h2c_ready;
    wire [31:0] pcie_awaddr, pcie_wdata, pcie_araddr, pcie_rdata;
    wire [3:0] pcie_wstrb;
    wire [1:0] pcie_bresp, pcie_rresp;
    wire pcie_awvalid, pcie_awready, pcie_wvalid, pcie_wready;
    wire pcie_bvalid, pcie_bready, pcie_arvalid, pcie_arready;
    wire pcie_rvalid, pcie_rready;
    wire [2:0] pcie_awprot, pcie_arprot;
    assign h2c_ready = 1'b1;
    pcie_dma dma (
        .sys_clk(sys_clk),.sys_clk_gt(sys_clk_gt),.sys_rst_n(sys_rst_n),
        .user_lnk_up(pcie_link_up),.pci_exp_rxp(pci_exp_rxp),.pci_exp_rxn(pci_exp_rxn),
        .pci_exp_txp(pci_exp_txp),.pci_exp_txn(pci_exp_txn),
        .axi_aclk(axi_clk),.axi_aresetn(axi_resetn),
        .usr_irq_req(1'b0),.usr_irq_ack(),.msi_enable(),.msi_vector_width(),
        .cfg_mgmt_addr(19'b0),.cfg_mgmt_write(1'b0),.cfg_mgmt_write_data(32'b0),
        .cfg_mgmt_byte_enable(4'b0),.cfg_mgmt_read(1'b0),.cfg_mgmt_read_data(),
        .cfg_mgmt_read_write_done(),
        .m_axis_h2c_tdata_0(h2c_data),.m_axis_h2c_tkeep_0(h2c_keep),
        .m_axis_h2c_tlast_0(h2c_last),.m_axis_h2c_tvalid_0(h2c_valid),
        .m_axis_h2c_tready_0(h2c_ready),
        .s_axis_c2h_tdata_0(64'b0),.s_axis_c2h_tkeep_0(8'b0),
        .s_axis_c2h_tlast_0(1'b0),.s_axis_c2h_tvalid_0(1'b0),
        .s_axis_c2h_tready_0(),
        .m_axil_awaddr(pcie_awaddr),.m_axil_awprot(pcie_awprot),
        .m_axil_awvalid(pcie_awvalid),.m_axil_awready(pcie_awready),
        .m_axil_wdata(pcie_wdata),.m_axil_wstrb(pcie_wstrb),
        .m_axil_wvalid(pcie_wvalid),.m_axil_wready(pcie_wready),
        .m_axil_bvalid(pcie_bvalid),.m_axil_bresp(pcie_bresp),.m_axil_bready(pcie_bready),
        .m_axil_araddr(pcie_araddr),.m_axil_arprot(pcie_arprot),
        .m_axil_arvalid(pcie_arvalid),.m_axil_arready(pcie_arready),
        .m_axil_rdata(pcie_rdata),.m_axil_rresp(pcie_rresp),
        .m_axil_rvalid(pcie_rvalid),.m_axil_rready(pcie_rready));

    wire pattern_update, pattern_applied;
    wire [15:0] pattern_n_low, pattern_n_high;
    wire phase_update, phase_absolute, phase_applied;
    wire [7:0] phase_code;
    wire [11:0] direct_status;
    wire driver_update;
    wire [4:0] driver_diffctrl_init;
    wire [6:0] driver_maincursor_init;
    reg driver_applied_reg=0;
    reg [4:0] driver_applied_diffctrl_reg=5'd24;
    reg [6:0] driver_applied_maincursor_reg=7'd80;
    wire driver_ready_init;
    pcie_qcs_control_bridge control_bridge (
        .axi_clk(axi_clk),.axi_resetn(axi_resetn),
        .s_axi_awaddr(pcie_awaddr),.s_axi_awvalid(pcie_awvalid),.s_axi_awready(pcie_awready),
        .s_axi_wdata(pcie_wdata),.s_axi_wstrb(pcie_wstrb),
        .s_axi_wvalid(pcie_wvalid),.s_axi_wready(pcie_wready),
        .s_axi_bresp(pcie_bresp),.s_axi_bvalid(pcie_bvalid),.s_axi_bready(pcie_bready),
        .s_axi_araddr(pcie_araddr),.s_axi_arvalid(pcie_arvalid),.s_axi_arready(pcie_arready),
        .s_axi_rdata(pcie_rdata),.s_axi_rresp(pcie_rresp),
        .s_axi_rvalid(pcie_rvalid),.s_axi_rready(pcie_rready),
        .init_clk(init_clk),.init_resetn(sys_rst_n),.vio_command(mgmt_vio_command),
        .i2c_status(mgmt_status),.module_select_n(module_select_n),
        .i2c_command(mgmt_command),.host_status(pcie_clock_status),
        .pattern_update(pattern_update),.pattern_n_low(pattern_n_low),
        .pattern_n_high(pattern_n_high),.pattern_applied(pattern_applied),
        .phase_update(phase_update),.phase_absolute(phase_absolute),
        .phase_code(phase_code),.phase_applied(phase_applied),
        .phase_status_init(direct_status),
        .driver_update(driver_update),.driver_diffctrl_init(driver_diffctrl_init),
        .driver_maincursor_init(driver_maincursor_init),
        .driver_ready_init(driver_ready_init),.driver_applied(driver_applied_reg),
        .driver_applied_diffctrl_init(driver_applied_diffctrl_reg),
        .driver_applied_maincursor_init(driver_applied_maincursor_reg));

    reg [20:0] start_count=0;
    reg gty_startup_reset=1'b1;
    always @(posedge init_clk) begin
        if (start_count < 21'd2000000) begin
            start_count <= start_count + 1'b1;
            gty_startup_reset <= 1'b1;
        end else gty_startup_reset <= 1'b0;
    end

    wire tx_userclk2, tx_userclk_active, tx_done;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg tx_done_meta=0, tx_done_sync=0;
    always @(posedge init_clk) begin tx_done_meta<=tx_done; tx_done_sync<=tx_done_meta; end
    assign driver_ready_init = tx_done_sync;

    // Move the pair of output-drive controls from init_clk through a stable
    // bundled-data mailbox into TXUSRCLK2. A PCIe command is acknowledged
    // only after the TX-domain registers have taken the new values.
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg [1:0] driver_req_sync=0;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg [1:0] driver_ack_sync=0;
    reg driver_req_toggle=0, driver_ack_toggle=0, driver_pending=0;
    reg [4:0] driver_hold_diffctrl=5'd24;
    reg [6:0] driver_hold_maincursor=7'd80;
    reg [4:0] tx_driver_diffctrl=5'd24;
    reg [6:0] tx_driver_maincursor=7'd80;
    always @(posedge init_clk) begin
        driver_ack_sync <= {driver_ack_sync[0], driver_ack_toggle};
        driver_applied_reg <= 1'b0;
        if (driver_update && !driver_pending) begin
            driver_hold_diffctrl <= driver_diffctrl_init;
            driver_hold_maincursor <= driver_maincursor_init;
            driver_req_toggle <= ~driver_req_toggle;
            driver_pending <= 1'b1;
        end
        if (driver_pending && driver_ack_sync[1] == driver_req_toggle) begin
            driver_pending <= 1'b0;
            driver_applied_diffctrl_reg <= driver_hold_diffctrl;
            driver_applied_maincursor_reg <= driver_hold_maincursor;
            driver_applied_reg <= 1'b1;
        end
    end
    always @(posedge tx_userclk2) begin
        driver_req_sync <= {driver_req_sync[0], driver_req_toggle};
        if (driver_req_sync[1] != driver_ack_toggle) begin
            tx_driver_diffctrl <= driver_hold_diffctrl;
            tx_driver_maincursor <= driver_hold_maincursor;
            driver_ack_toggle <= driver_req_sync[1];
        end
    end

    // U41 OUT9 reference input; PCIe and U24 control domains stay separate.
    wire gty_refclk, gty_refclk_div2, gty_refclk_monitor_clk;
    IBUFDS_GTE4 #(.REFCLK_EN_TX_PATH(1'b0),.REFCLK_HROW_CK_SEL(2'b01),
                  .REFCLK_ICNTL_RX(2'b00)) gty_refclk_buffer (
        .I(gty_refclk_p),.IB(gty_refclk_n),.CEB(1'b0),.O(gty_refclk),
        .ODIV2(gty_refclk_div2));
    BUFG_GT refclk_monitor_buffer (.I(gty_refclk_div2),.CE(1'b1),.CEMASK(1'b0),
        .CLR(1'b0),.CLRMASK(1'b0),.DIV(3'b000),.O(gty_refclk_monitor_clk));
    reg refclk1_active=0, tx_userclk2_active=0;
    reg [15:0] refclk_heartbeat_count=0;
    reg refclk_heartbeat=0;
    always @(posedge gty_refclk_monitor_clk) begin
        if (&refclk_heartbeat_count) begin refclk_heartbeat_count<=0; refclk_heartbeat<=~refclk_heartbeat; end
        else refclk_heartbeat_count<=refclk_heartbeat_count+1'b1;
    end
    reg refclk_odiv2_toggle=0;
    always @(posedge gty_refclk_monitor_clk) refclk_odiv2_toggle<=~refclk_odiv2_toggle;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg refclk_odiv2_toggle_meta=0, refclk_odiv2_toggle_sync=0;
    reg refclk_odiv2_toggle_previous=0;
    wire refclk_odiv2_edge_seen=refclk_odiv2_toggle_sync ^ refclk_odiv2_toggle_previous;
    localparam [27:0] REFCLK_MEASUREMENT_CYCLES=28'd200000000;
    reg [27:0] refclk_measurement_cycles=0;
    reg [31:0] refclk_odiv2_edges=0, refclk1_frequency_hz=0;
    always @(posedge init_clk) begin
        refclk_odiv2_toggle_meta<=refclk_odiv2_toggle;
        refclk_odiv2_toggle_sync<=refclk_odiv2_toggle_meta;
        refclk_odiv2_toggle_previous<=refclk_odiv2_toggle_sync;
        if (!refclk1_active) begin
            refclk_measurement_cycles<=0; refclk_odiv2_edges<=0; refclk1_frequency_hz<=0;
        end else if (refclk_measurement_cycles==REFCLK_MEASUREMENT_CYCLES-1'b1) begin
            refclk1_frequency_hz<=(refclk_odiv2_edges+refclk_odiv2_edge_seen)<<1;
            refclk_measurement_cycles<=0; refclk_odiv2_edges<=0;
        end else begin
            refclk_measurement_cycles<=refclk_measurement_cycles+1'b1;
            if (refclk_odiv2_edge_seen) refclk_odiv2_edges<=refclk_odiv2_edges+1'b1;
        end
    end

    wire [127:0] tx_pattern_data;
    wire [15:0] active_n_low, active_n_high;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg [1:0] req_sync=0, ack_sync=0;
    reg pattern_req_toggle=0, pattern_pending=0, pattern_applied_reg=0;
    reg [15:0] pattern_hold_low=1, pattern_hold_high=1;
    reg [15:0] tx_config_low=1, tx_config_high=1;
    reg tx_config_valid=0, tx_config_inflight=0, tx_ack_toggle=0;
    wire pattern_config_done;
    always @(posedge init_clk) begin
        ack_sync<={ack_sync[0],tx_ack_toggle};
        pattern_applied_reg<=0;
        if (pattern_update && !pattern_pending) begin
            pattern_hold_low<=pattern_n_low; pattern_hold_high<=pattern_n_high;
            pattern_req_toggle<=~pattern_req_toggle; pattern_pending<=1;
        end
        if (pattern_pending && ack_sync[1]==pattern_req_toggle) begin
            pattern_pending<=0; pattern_applied_reg<=1;
        end
    end
    assign pattern_applied=pattern_applied_reg;
    always @(posedge tx_userclk2) begin
        req_sync<={req_sync[0],pattern_req_toggle}; tx_config_valid<=0;
        if (!tx_done) begin
            tx_ack_toggle<=0; tx_config_inflight<=0;
            tx_config_low<=1; tx_config_high<=1; tx_config_valid<=0;
        end else begin
            if (tx_config_inflight && pattern_config_done) begin
                tx_ack_toggle<=req_sync[1]; tx_config_inflight<=0;
            end
            if (!tx_config_inflight && req_sync[1]!=tx_ack_toggle) begin
                tx_config_low<=pattern_hold_low; tx_config_high<=pattern_hold_high;
                tx_config_valid<=1; tx_config_inflight<=1;
            end
        end
    end
    raw_pattern_word #(.DATA_WIDTH(128),.COUNT_WIDTH(16)) pattern_source (
        .clk(tx_userclk2),.rst(!tx_done),.config_valid(tx_config_valid),
        .config_n_low(tx_config_low),.config_n_high(tx_config_high),
        .config_done(pattern_config_done),.tx_data(tx_pattern_data),
        .active_n_low(active_n_low),.active_n_high(active_n_high));

    reg phase_req_toggle=0;
    wire phase_ack_toggle, phase_error_toggle;
    wire [4:0] phase_stepsize;
    wire phase_enable, direct_override_request;
    wire [7:0] vio_direct_command;
    reg [7:0] direct_command=0;
    reg vio_direct_ack=0, direct_pending=0, direct_from_pcie=0;
    reg direct_pcie_done=0, direct_pcie_error=0;
    reg phase_pcie_waiting=0;
    reg [6:0] phase_pcie_code=0;
    reg [11:0] direct_status_snapshot=0;
    (* KEEP="TRUE" *) wire [11:0] direct_status_kept=direct_status;
    always @(posedge init_clk)
        direct_status_snapshot<={direct_status[11:2],direct_status[1]||direct_pending,vio_direct_ack};
    (* ASYNC_REG="TRUE" *) reg [1:0] direct_override_tx=0, direct_override_return=0;
    always @(posedge tx_userclk2) direct_override_tx<={direct_override_tx[0],direct_override_request};
    always @(posedge init_clk) direct_override_return<={direct_override_return[0],direct_override_tx[1]};
    (* ASYNC_REG="TRUE" *) reg [1:0] tx_active_sync=0;
    wire [9:0] pi_drp_addr;
    wire [15:0] pi_drp_di, pi_drp_do;
    wire pi_drp_en, pi_drp_we, pi_drp_rdy;
    reg phase_pending=0;
    (* ASYNC_REG="TRUE" *) reg [1:0] phase_ack_sync=0, phase_error_sync=0;
    reg phase_error_seen=0, phase_error_reg=0, phase_applied_reg=0;
    wire relative_slot_ready=!phase_pending && !direct_override_request && tx_active_sync[1];
    wire absolute_phase_ready=!phase_pending && !direct_pending && !direct_status[2] && tx_active_sync[1];
    always @(posedge init_clk) begin
        direct_pcie_done<=0; direct_pcie_error<=0;
        if (phase_update && phase_absolute) begin
            // Preserve a host request until TX reset completes and the DRP
            // controller can accept it; never lose a one-cycle command pulse.
            phase_pcie_waiting<=1;
            phase_pcie_code<=phase_code[6:0];
        end
        if (direct_pending && direct_status[0]==direct_command[7]) begin
            direct_pending<=0;
            if (direct_from_pcie) begin
                direct_pcie_done<=1;
                direct_pcie_error<=direct_status[2] || !direct_status[4];
            end else vio_direct_ack<=~vio_direct_ack;
        end else if (phase_pcie_waiting && absolute_phase_ready) begin
            direct_command<={~direct_status[0],phase_pcie_code};
            direct_from_pcie<=1; direct_pending<=1;
            phase_pcie_waiting<=0;
        end else if (absolute_phase_ready && vio_direct_command[7]!=vio_direct_ack) begin
            direct_command<={~direct_status[0],vio_direct_command[6:0]};
            direct_from_pcie<=0; direct_pending<=1;
        end
    end
    node_pi_direct_vio pi_direct_probe (.clk(init_clk),.probe_in0(direct_status_snapshot),
                                         .probe_out0(vio_direct_command));
    txpi_direct_code direct_pi (
        .clk(init_clk),.tx_ready(tx_active_sync[1]),.relative_busy(phase_pending||phase_update),
        .override_active(direct_override_return[1]),.command(direct_command),
        .status(direct_status),.override_request(direct_override_request),
        .drp_addr(pi_drp_addr),.drp_en(pi_drp_en),.drp_we(pi_drp_we),.drp_di(pi_drp_di),
        .drp_do(pi_drp_do),.drp_rdy(pi_drp_rdy));
    assign phase_applied=direct_pcie_done;
    always @(posedge init_clk) begin
        phase_ack_sync<={phase_ack_sync[0],phase_ack_toggle};
        tx_active_sync<={tx_active_sync[0],tx_done};
        phase_error_sync<={phase_error_sync[0],phase_error_toggle};
        phase_applied_reg<=0; phase_error_reg<=0;
        if (phase_update && !phase_absolute && relative_slot_ready) begin
            phase_req_toggle<=~phase_req_toggle; phase_pending<=1;
        end
        if (phase_pending && phase_ack_sync[1]==phase_req_toggle) begin
            phase_pending<=0; phase_applied_reg<=1;
            phase_error_reg<=phase_error_sync[1]!=phase_error_seen;
            phase_error_seen<=phase_error_sync[1];
        end
    end
    txpi_phase_stepper phase_stepper (.clk(tx_userclk2),.tx_ready(tx_done),
        .request_toggle(phase_req_toggle),.phase_delta(8'sd0),.ack_toggle(phase_ack_toggle),
        .error_toggle(phase_error_toggle),.step_size(phase_stepsize),.enable(phase_enable));

    wire [0:0] qpll1_lock;
    qcs_raw_gty_tx_diag raw_transmitter (
        .gtwiz_userclk_tx_reset_in(gty_startup_reset),.gtwiz_userclk_tx_srcclk_out(),
        .gtwiz_userclk_tx_usrclk_out(),.gtwiz_userclk_tx_usrclk2_out(tx_userclk2),
        .gtwiz_userclk_tx_active_out(tx_userclk_active),.gtwiz_userclk_rx_active_in(1'b0),
        .gtwiz_reset_clk_freerun_in(init_clk),.gtwiz_reset_all_in(gty_startup_reset),
        .gtwiz_reset_tx_pll_and_datapath_in(1'b0),.gtwiz_reset_tx_datapath_in(1'b0),
        .gtwiz_reset_rx_pll_and_datapath_in(1'b0),.gtwiz_reset_rx_datapath_in(1'b0),
        .gtwiz_reset_rx_cdr_stable_out(),.gtwiz_reset_tx_done_out(tx_done),
        .gtwiz_reset_rx_done_out(),.txpippmen_in(phase_enable&&!direct_override_tx[1]),
        .txpippmovrden_in(direct_override_tx[1]),.drpclk_in(init_clk),
        .drpaddr_in(pi_drp_addr),.drpen_in(pi_drp_en),.drpwe_in(pi_drp_we),
        .drpdi_in(pi_drp_di),.drpdo_out(pi_drp_do),.drprdy_out(pi_drp_rdy),
        .txpippmpd_in(1'b0),.txpippmsel_in(1'b1),.txpippmstepsize_in(phase_stepsize),
        .txdiffctrl_in(tx_driver_diffctrl),.txmaincursor_in(tx_driver_maincursor),
        .gtwiz_userdata_tx_in(tx_pattern_data),.gtwiz_userdata_rx_out(),
        .gtrefclk00_in(1'b0),.gtrefclk01_in(gty_refclk),.qpll0outclk_out(),
        .qpll0outrefclk_out(),.qpll1lock_out(qpll1_lock),.qpll1outclk_out(),
        .qpll1outrefclk_out(),.gtyrxn_in(1'b0),.gtyrxp_in(1'b0),
        .rxusrclk_in(1'b0),.rxusrclk2_in(1'b0),.gtpowergood_out(),
        .gtytxn_out(gty_txn),.gtytxp_out(gty_txp),.rxoutclk_out(),
        .rxpmaresetdone_out(),.txpmaresetdone_out());

    reg [15:0] txclk_heartbeat_count=0;
    reg txclk_heartbeat=0;
    always @(posedge tx_userclk2) begin
        if (&txclk_heartbeat_count) begin txclk_heartbeat_count<=0; txclk_heartbeat<=~txclk_heartbeat; end
        else txclk_heartbeat_count<=txclk_heartbeat_count+1'b1;
    end
    localparam [24:0] HEARTBEAT_TIMEOUT_CYCLES=25'd20000000;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg refclk_hb_meta=0, refclk_hb_sync=0;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg txclk_hb_meta=0, txclk_hb_sync=0;
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg qpll1_lock_meta=0, qpll1_lock_sync=0;
    reg refclk_hb_previous=0, txclk_hb_previous=0;
    reg [24:0] refclk_hb_watchdog=0, txclk_hb_watchdog=0;
    always @(posedge init_clk) begin
        refclk_hb_meta<=refclk_heartbeat; refclk_hb_sync<=refclk_hb_meta;
        txclk_hb_meta<=txclk_heartbeat; txclk_hb_sync<=txclk_hb_meta;
        qpll1_lock_meta<=qpll1_lock[0]; qpll1_lock_sync<=qpll1_lock_meta;
        if (refclk_hb_sync!=refclk_hb_previous) begin
            refclk_hb_previous<=refclk_hb_sync; refclk_hb_watchdog<=0; refclk1_active<=1;
        end else if (refclk_hb_watchdog==HEARTBEAT_TIMEOUT_CYCLES-1'b1) begin
            refclk_hb_watchdog<=HEARTBEAT_TIMEOUT_CYCLES; refclk1_active<=0;
        end else if (refclk_hb_watchdog<HEARTBEAT_TIMEOUT_CYCLES) refclk_hb_watchdog<=refclk_hb_watchdog+1'b1;
        if (txclk_hb_sync!=txclk_hb_previous) begin
            txclk_hb_previous<=txclk_hb_sync; txclk_hb_watchdog<=0; tx_userclk2_active<=1;
        end else if (txclk_hb_watchdog==HEARTBEAT_TIMEOUT_CYCLES-1'b1) begin
            txclk_hb_watchdog<=HEARTBEAT_TIMEOUT_CYCLES; tx_userclk2_active<=0;
        end else if (txclk_hb_watchdog<HEARTBEAT_TIMEOUT_CYCLES) txclk_hb_watchdog<=txclk_hb_watchdog+1'b1;
    end
    node_gty_diag_vio diagnostic_probe (.clk(init_clk),.probe_in0(refclk1_active),
        .probe_in1(qpll1_lock_sync),.probe_in2(tx_userclk2_active),.probe_in3(tx_done_sync),
        .probe_in4(refclk1_frequency_hz),.probe_in5(2'b00),.probe_out0());

    localparam integer TRIGGER_DIV=2048;
    reg [10:0] trigger_count=0;
    reg trigger_reg=0;
    always @(posedge tx_userclk2) begin
        if (!tx_done || pattern_config_done) begin trigger_count<=0; trigger_reg<=0; end
        else if (trigger_count==TRIGGER_DIV-1) begin trigger_count<=0; trigger_reg<=1; end
        else begin trigger_count<=trigger_count+1'b1; trigger_reg<=0; end
    end
    wire j17_ddr;
    ODDRE1 #(.IS_C_INVERTED(1'b0),.IS_D1_INVERTED(1'b0),.IS_D2_INVERTED(1'b0),.SRVAL(1'b0))
        forward_clock (.Q(j17_ddr),.C(timing_clk),.D1(1'b1),.D2(1'b0),.SR(1'b0));
    OBUF j17_clock_buffer (.I(j17_ddr),.O(j17_clock_out));
    wire [255:0] timing_status;
    server_pulse_output pulse_output (.timing_clk(timing_clk),.mgmt_clk(init_clk),
        .timing_status(timing_status),.pulse_out(j17_pulse_out));
    timing_frequency_monitor meter (.timing_clk(timing_clk),.ref_clk(init_clk),.status(timing_status));
    node_timing_vio timing_probe (.clk(init_clk),.probe_in0(timing_status));
    txpi_phase_monitor phase_monitor (.mgmt_clk(init_clk),.ref_clk(gty_refclk_monitor_clk),
        .measured_clk(tx_userclk2));
endmodule

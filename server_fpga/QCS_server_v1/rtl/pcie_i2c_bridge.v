// PCIe MMIO-to-I2C bridge for the isolated clock-control build.
// Host access is via XDMA AXI4-Lite Master BAR -> this AXI-Lite slave.
// I2C ownership is arbitrated against the existing management VIO.
module pcie_i2c_bridge (
    input wire axi_clk, input wire axi_resetn,
    input wire [31:0] s_axi_awaddr, input wire s_axi_awvalid, output reg s_axi_awready,
    input wire [31:0] s_axi_wdata, input wire [3:0] s_axi_wstrb,
    input wire s_axi_wvalid, output reg s_axi_wready,
    output reg [1:0] s_axi_bresp, output reg s_axi_bvalid, input wire s_axi_bready,
    input wire [31:0] s_axi_araddr, input wire s_axi_arvalid, output reg s_axi_arready,
    output reg [31:0] s_axi_rdata, output reg [1:0] s_axi_rresp,
    output reg s_axi_rvalid, input wire s_axi_rready,
    input wire init_clk, input wire init_resetn,
    input wire [39:0] vio_command, input wire [31:0] i2c_status,
    input wire [1:0] module_select_n,
    output reg [39:0] i2c_command,
    output wire [31:0] host_status
);
    localparam [31:0] ID_WORD = 32'h51434C4B; // "QCLK"
    reg [30:0] command_low_axi = 0;
    reg [7:0] command_high_axi = 0;
    reg lock_request_axi = 0;
    reg start_toggle_axi = 0;
    (* ASYNC_REG = "TRUE" *) reg host_lock_meta_axi = 0, host_lock_sync_axi = 0;
    (* ASYNC_REG = "TRUE" *) reg host_busy_meta_axi = 0, host_busy_sync_axi = 0;
    (* ASYNC_REG = "TRUE" *) reg host_fault_meta_axi = 0, host_fault_sync_axi = 0;
    // Completion fields cross as a bundled-data snapshot. The init-clock
    // domain holds them until the next transaction; the synchronized ACK
    // toggle arrives only after the fields have settled.
    reg [28:0] status_snapshot_axi = 0;
    assign host_status = {status_snapshot_axi[28:13], status_snapshot_axi[12:5],
                          status_snapshot_axi[4:1], host_fault_sync_axi,
                          status_snapshot_axi[0], host_lock_sync_axi, host_busy_sync_axi};

    reg aw_hold = 0, w_hold = 0;
    reg [31:0] awaddr_hold = 0, wdata_hold = 0;
    reg [3:0] wstrb_hold = 0;
    reg [31:0] read_mux;
    (* ASYNC_REG = "TRUE" *) reg lock_meta = 0, lock_sync = 0;
    (* ASYNC_REG = "TRUE" *) reg start_meta = 0, start_sync = 0;
    (* ASYNC_REG = "TRUE" *) reg [38:0] cmd_meta = 0, cmd_sync = 0;
    (* ASYNC_REG = "TRUE" *) reg vio_req_meta = 0, vio_req_sync = 0;
    (* ASYNC_REG = "TRUE" *) reg host_ack_meta_axi = 0, host_ack_sync_axi = 0;
    reg host_ack_seen_axi = 0;
    reg start_seen = 0, vio_req_seen = 0;
    reg lock_granted = 0, transaction_busy = 0;
    reg transaction_host = 0;
    reg [15:0] i2c_seq_before = 0;
    reg [15:0] host_done_count = 0;
    reg host_success = 0;
    reg [7:0] host_error = 0, host_read_data = 0;
    reg host_lock_fault = 0;
    reg host_ack_toggle = 0;
    reg start_pending = 0;
    reg [38:0] payload_hold = 0;
    reg i2c_req_toggle = 0;

    always @* begin
        case (s_axi_araddr[7:2])
            6'h00: read_mux = ID_WORD;
            6'h01: read_mux = host_status;
            6'h02: read_mux = {31'b0, lock_request_axi};
            6'h03: read_mux = {command_low_axi, 1'b0};
            6'h04: read_mux = {24'b0, command_high_axi};
            6'h05: read_mux = host_status;
            default: read_mux = 0;
        endcase
    end

    always @(posedge axi_clk) begin
        host_lock_meta_axi <= lock_granted;
        host_lock_sync_axi <= host_lock_meta_axi;
        host_busy_meta_axi <= transaction_busy;
        host_busy_sync_axi <= host_busy_meta_axi;
        host_fault_meta_axi <= host_lock_fault;
        host_fault_sync_axi <= host_fault_meta_axi;
        host_ack_meta_axi <= host_ack_toggle; host_ack_sync_axi <= host_ack_meta_axi;
        if (!axi_resetn) begin
            s_axi_awready <= 0; s_axi_wready <= 0;
            s_axi_bresp <= 0; s_axi_bvalid <= 0;
            s_axi_arready <= 0; s_axi_rdata <= 0;
            s_axi_rresp <= 0; s_axi_rvalid <= 0;
            aw_hold <= 0; w_hold <= 0;
            command_low_axi <= 0; command_high_axi <= 0;
            lock_request_axi <= 0; start_toggle_axi <= 0;
            status_snapshot_axi <= 0; host_ack_seen_axi <= 0;
        end else begin
            s_axi_awready <= !aw_hold && !s_axi_bvalid;
            s_axi_wready <= !w_hold && !s_axi_bvalid;
            if (s_axi_awready && s_axi_awvalid) begin
                awaddr_hold <= s_axi_awaddr; aw_hold <= 1;
            end
            if (s_axi_wready && s_axi_wvalid) begin
                wdata_hold <= s_axi_wdata; wstrb_hold <= s_axi_wstrb; w_hold <= 1;
            end
            if (aw_hold && w_hold && !s_axi_bvalid) begin
                s_axi_bresp <= 0; s_axi_bvalid <= 1;
                aw_hold <= 0; w_hold <= 0;
                if (wstrb_hold[0]) begin
                    case (awaddr_hold[7:2])
                        6'h02: lock_request_axi <= wdata_hold[0];
                        6'h03: command_low_axi <= wdata_hold[30:0];
                        6'h04: command_high_axi <= wdata_hold[7:0];
                        6'h05: if (wdata_hold == 32'h0000C10C) start_toggle_axi <= ~start_toggle_axi;
                        default: begin end
                    endcase
                end
            end
            if (s_axi_bvalid && s_axi_bready) s_axi_bvalid <= 0;
            if (host_ack_sync_axi != host_ack_seen_axi) begin
                host_ack_seen_axi <= host_ack_sync_axi;
                status_snapshot_axi <= {host_done_count, host_read_data,
                                        host_error[3:0], host_success};
            end
            s_axi_arready <= !s_axi_rvalid;
            if (s_axi_arready && s_axi_arvalid) begin
                s_axi_rdata <= read_mux; s_axi_rresp <= 0; s_axi_rvalid <= 1;
            end
            if (s_axi_rvalid && s_axi_rready) s_axi_rvalid <= 0;
        end
    end

    always @(posedge init_clk) begin
        lock_meta <= lock_request_axi; lock_sync <= lock_meta;
        start_meta <= start_toggle_axi; start_sync <= start_meta;
        cmd_meta <= {command_high_axi, command_low_axi}; cmd_sync <= cmd_meta;
        vio_req_meta <= vio_command[31]; vio_req_sync <= vio_req_meta;

        if (!init_resetn) begin
            lock_granted <= 0; transaction_busy <= 0; transaction_host <= 0;
            i2c_req_toggle <= 0; i2c_command <= 0; start_seen <= 0;
            vio_req_seen <= 0; start_pending <= 0; payload_hold <= 0;
            i2c_seq_before <= 0; host_done_count <= 0;
            host_success <= 0; host_error <= 0; host_read_data <= 0;
            host_lock_fault <= 0;
            host_ack_toggle <= 0;
        end else begin
            // Consume VIO toggles while the host owns the bus, so an old VIO
            // request cannot execute unexpectedly when host ownership ends.
            if (lock_granted || lock_sync) vio_req_seen <= vio_req_sync;

            if (!lock_sync) begin
                if (lock_granted && !transaction_busy) lock_granted <= 0;
                host_lock_fault <= 0;
                if (lock_granted) vio_req_seen <= vio_req_sync;
            end
            if (lock_sync && !lock_granted && !transaction_busy && !i2c_status[0]) begin
                if (vio_req_sync != vio_req_seen) begin
                    // Drain a request already issued by VIO before granting lock.
                    payload_hold <= {vio_command[39:32], vio_command[30:0]};
                    i2c_command <= {vio_command[39:32], ~i2c_req_toggle, vio_command[30:0]};
                    i2c_req_toggle <= ~i2c_req_toggle;
                    vio_req_seen <= vio_req_sync;
                    i2c_seq_before <= i2c_status[31:16];
                    transaction_busy <= 1; transaction_host <= 0;
                end else if (module_select_n == 2'b10) begin
                    lock_granted <= 1;
                    host_lock_fault <= 0;
                end else host_lock_fault <= 1;
            end

            if (start_sync != start_seen && !start_pending) begin
                start_seen <= start_sync;
                start_pending <= 1;
            end
            // AXI payload has been stable since before START; capture after
            // the synchronized toggle has arrived in this clock domain.
            if (start_pending && lock_granted && !transaction_busy && !i2c_status[0]) begin
                if (module_select_n == 2'b10) begin
                    payload_hold <= cmd_sync;
                    i2c_command <= {cmd_sync[38:31], ~i2c_req_toggle, cmd_sync[30:0]};
                    i2c_req_toggle <= ~i2c_req_toggle;
                    i2c_seq_before <= i2c_status[31:16];
                    transaction_busy <= 1; transaction_host <= 1;
                end else begin
                    host_done_count <= host_done_count + 1'b1;
                    host_success <= 0;
                    host_error <= 4'hE;
                    host_ack_toggle <= ~host_ack_toggle;
                end
                start_pending <= 0;
            end
            if (transaction_busy && i2c_status[31:16] != i2c_seq_before) begin
                transaction_busy <= 0;
                if (transaction_host) begin
                    host_done_count <= host_done_count + 1'b1;
                    host_success <= i2c_status[2];
                    host_error <= i2c_status[7:4];
                    host_read_data <= i2c_status[15:8];
                    host_ack_toggle <= ~host_ack_toggle;
                end
            end
        end
    end
endmodule

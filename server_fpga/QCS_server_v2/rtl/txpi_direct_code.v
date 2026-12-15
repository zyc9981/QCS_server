// Apply an absolute GTYE4 TX PI code via channel DRP. Once selected,
// direct mode owns the PI until FPGA reconfiguration.
module txpi_direct_code (
    input wire clk,
    input wire tx_ready,
    input wire relative_busy,
    input wire override_active,
    input wire [7:0] command,
    output wire [11:0] status,
    output reg override_request = 1'b0,
    output wire [9:0] drp_addr,
    output reg drp_en = 1'b0,
    output reg drp_we = 1'b0,
    output reg [15:0] drp_di = 16'h0000,
    input wire [15:0] drp_do,
    input wire drp_rdy
);
    localparam [3:0] IDLE=0, OVERRIDE=1, READ=2, WRITE_LOW=3,
                     WRITE_HIGH=4, CLEAR=5, VERIFY=6, FAULT=7;
    reg [3:0] state = IDLE;
    reg command_ack = 1'b0;
    reg active_request = 1'b0;
    reg valid = 1'b0;
    reg [6:0] code = 7'b0;
    reg [6:0] requested_code = 7'b0;
    reg [7:0] saved_upper = 8'b0;
    reg [15:0] timeout_count = 16'b0;
    assign drp_addr = 10'h09a;
    assign status = {code, valid, override_active, state == FAULT,
                     state != IDLE && state != FAULT, command_ack};

    always @(posedge clk) begin
        drp_en <= 0;
        drp_we <= 0;
        if (state == IDLE) begin
            timeout_count <= 0;
            if (!tx_ready) valid <= 0;
            if (tx_ready && !relative_busy && command[7] != command_ack) begin
                active_request <= command[7];
                requested_code <= command[6:0];
                override_request <= 1;
                valid <= 0;
                state <= OVERRIDE;
            end
        end else if (state != FAULT) begin
            timeout_count <= timeout_count + 1'b1;
            if (!tx_ready || (&timeout_count)) begin
                state <= FAULT;
                command_ack <= active_request;
            end else begin
                case (state)
                    OVERRIDE: if (override_active) begin
                        drp_en <= 1;
                        state <= READ;
                    end
                    READ: if (drp_rdy) begin
                        saved_upper <= drp_do[15:8];
                        drp_di <= {drp_do[15:8], 1'b0, requested_code};
                        drp_en <= 1;
                        drp_we <= 1;
                        state <= WRITE_LOW;
                    end
                    WRITE_LOW: if (drp_rdy) begin
                        drp_di <= {saved_upper, 1'b1, requested_code};
                        drp_en <= 1;
                        drp_we <= 1;
                        state <= WRITE_HIGH;
                    end
                    WRITE_HIGH: if (drp_rdy) begin
                        drp_di <= {saved_upper, 1'b0, requested_code};
                        drp_en <= 1;
                        drp_we <= 1;
                        state <= CLEAR;
                    end
                    CLEAR: if (drp_rdy) begin
                        drp_en <= 1;
                        state <= VERIFY;
                    end
                    VERIFY: if (drp_rdy) begin
                        command_ack <= active_request;
                        if (drp_do == {saved_upper, 1'b0, requested_code}) begin
                            code <= requested_code;
                            valid <= 1;
                            state <= IDLE;
                        end else state <= FAULT;
                    end
                    default: state <= FAULT;
                endcase
            end
        end
    end
endmodule

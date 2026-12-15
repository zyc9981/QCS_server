// Translate the independent UART/VIO request toggles into one engine stream.
// Switching ownership must never itself launch an I2C transaction. A UART
// operation keeps ownership across both writes. VIO requests made during that
// ownership are discarded, not replayed later; use only one host interface.
module i2c_command_arbiter (
    input wire clk,
    input wire uart_owner,
    input wire [95:0] uart_command,
    input wire [95:0] vio_command,
    input wire [31:0] engine_status,
    output reg [95:0] engine_command = 96'b0,
    output wire [31:0] uart_status,
    output wire [31:0] vio_status
);
    reg uart_seen = 0, vio_seen = 0;
    reg in_flight = 0, active_uart = 0;
    reg [15:0] sequence_before = 0, uart_sequence = 0;
    reg [15:0] uart_result = 0;
    wire busy = in_flight || engine_status[0];
    // UART sees completions for its own requests only. In particular, an
    // already-running VIO command cannot satisfy a new UART request.
    assign uart_status = {uart_sequence, uart_result[15:1], busy};
    assign vio_status = {engine_status[31:1], busy};

    always @(posedge clk) begin
        if (uart_owner) vio_seen <= vio_command[31];
        if (in_flight) begin
            if (engine_status[31:16] != sequence_before &&
                engine_status[1] && !engine_status[0]) begin
                in_flight <= 0;
                if (active_uart) begin
                    uart_sequence <= uart_sequence + 1'b1;
                    uart_result <= engine_status[15:0];
                end
            end
        end else if (!engine_status[0]) begin
            if (uart_owner && uart_command[31] != uart_seen) begin
                uart_seen <= uart_command[31];
                engine_command <= uart_command;
                engine_command[31] <= ~engine_command[31];
                sequence_before <= engine_status[31:16];
                active_uart <= 1;
                in_flight <= 1;
            end else if (!uart_owner && vio_command[31] != vio_seen) begin
                vio_seen <= vio_command[31];
                engine_command <= vio_command;
                engine_command[31] <= ~engine_command[31];
                sequence_before <= engine_status[31:16];
                active_uart <= 0;
                in_flight <= 1;
            end
        end
    end
endmodule

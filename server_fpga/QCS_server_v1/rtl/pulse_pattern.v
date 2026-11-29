// Eight serial bits per word, bit 0 transmitted first. 120 bits/reference.
// Configuration is a held mailbox: multiplier[7:0], width[15:8],
// enable[16], request toggle[17]. Update pauses this output for eight words.
module pulse_pattern (
    input wire clk,
    input wire reset,
    input wire [31:0] command,
    output reg [7:0] data = 0,
    output reg [7:0] multiplier = 5,
    output reg [7:0] pulse_bits = 1,
    output reg [7:0] period_bits = 24,
    output reg enabled = 0,
    output reg ack = 0,
    output reg [7:0] error = 0,
    output wire running
);
    reg [7:0] phase = 0;
    reg [3:0] blank_words = 8;
    reg first_command = 1;
    reg [7:0] requested_period;
    always @* begin
        case (command[7:0])
            1: requested_period = 120;
            2: requested_period = 60;
            3: requested_period = 40;
            4: requested_period = 30;
            5: requested_period = 24;
            6: requested_period = 20;
            8: requested_period = 15;
            10: requested_period = 12;
            12: requested_period = 10;
            default: requested_period = 0;
        endcase
    end
    wire request_valid = requested_period != 0 && command[15:8] != 0
                         && command[15:8] < requested_period
                         && command[31:18] == 0;
    assign running = enabled && blank_words == 0 && !reset;
    reg [7:0] next_data;
    reg [8:0] position;
    integer bit_index;
    always @* begin
        next_data = 0;
        position = 0;
        for (bit_index = 0; bit_index < 8; bit_index = bit_index+1) begin
            position = {1'b0,phase} + bit_index;
            if (position >= period_bits) position = position-period_bits;
            next_data[bit_index] = position < pulse_bits;
        end
    end
    always @(posedge clk) begin
        if (reset) begin
            data <= 0;
            phase <= 0;
            blank_words <= 8;
            first_command <= 1;
        end else if (first_command || command[17] != ack) begin
            first_command <= 0;
            ack <= command[17];
            if (request_valid) begin
                multiplier <= command[7:0];
                pulse_bits <= command[15:8];
                period_bits <= requested_period;
                enabled <= command[16];
                error <= 0;
                data <= 0;
                phase <= 0;
                blank_words <= 8;
            end else begin
                // Reject invalid commands, retaining the preceding settings.
                error <= requested_period == 0 ? 1 :
                         (command[31:18] != 0 ? 3 : 2);
                if (running) begin
                    data <= next_data;
                    phase <= phase+8 >= period_bits ? phase+8-period_bits : phase+8;
                end else data <= 0;
            end
        end else if (blank_words != 0) begin
            blank_words <= blank_words-1'b1;
            data <= 0;
            phase <= 0;
        end else if (enabled) begin
            data <= next_data;
            phase <= phase+8 >= period_bits ? phase+8-period_bits : phase+8;
        end else begin
            data <= 0;
            phase <= 0;
        end
    end
endmodule

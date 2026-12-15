// Framed CP2103 UART control for the motherboard U24 Si5341.
// UART and I2C both run in the fixed 200 MHz U31 reference domain.
// UART packet: A5 5A, version, opcode, command_id[31:0] big-endian,
// payload_length, payload, CRC16-CCITT-FALSE (big-endian; over version..payload).
// Request opcodes: 01=apply N1 (6 bytes), 02=read U24 register
// (mux, 7-bit I2C address, register high, register low, page-select),
// 03=ping (no payload), 04=set raw TX pattern, 05=TX PI phase step (signed int8, -64..64).
// Replies use opcode|80 and payload starts with status.
module uart_clock_control_v3_test04 #(
    parameter integer CLK_HZ = 200000000,
    parameter integer BAUD = 921600,
    parameter integer I2C_TIMEOUT_TICKS = 40000000 // 200 ms at 200 MHz
)(
    input wire clk,
    input wire uart_rxd,
    output wire uart_txd,
    output reg [95:0] i2c_command = 96'b0,
    input wire [31:0] i2c_status,
    output wire i2c_owner,
    output reg pattern_update = 1'b0,
    output reg [15:0] pattern_n_low = 16'd1,
    output reg [15:0] pattern_n_high = 16'd1,
    input wire pattern_ready,
    input wire pattern_applied,
    input wire phase_ready,
    input wire absolute_phase_ready,
    output reg phase_absolute = 1'b0,
    input wire phase_applied,
    input wire phase_error,
    output reg phase_update = 1'b0,
    output reg signed [7:0] phase_step = 0
);
    localparam integer BAUD_DIV = (CLK_HZ + BAUD/2) / BAUD;
    localparam integer HALF_BAUD = BAUD_DIV / 2;

    // Synchronize the CP2103 RXD input before UART sampling.
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg [1:0] rx_sync = 2'b11;
    always @(posedge clk) rx_sync <= {rx_sync[0], uart_rxd};

    reg [7:0] rx_data = 0;
    reg rx_valid = 0;
    reg [15:0] rx_timer = 0;
    reg [3:0] rx_bit = 0;
    reg [31:0] rx_countdown = 0;
    reg [1:0] rx_state = 0;
    localparam RX_IDLE=0, RX_START=1, RX_DATA=2, RX_STOP=3;
    always @(posedge clk) begin
        rx_valid <= 1'b0;
        case (rx_state)
            RX_IDLE: if (!rx_sync[1]) begin
                rx_state <= RX_START;
                rx_countdown <= HALF_BAUD;
            end
            RX_START: if (rx_countdown != 0) rx_countdown <= rx_countdown - 1'b1;
                else if (!rx_sync[1]) begin
                    rx_state <= RX_DATA; rx_bit <= 0; rx_countdown <= BAUD_DIV-1;
                end else rx_state <= RX_IDLE;
            RX_DATA: if (rx_countdown != 0) rx_countdown <= rx_countdown - 1'b1;
                else begin
                    rx_data[rx_bit] <= rx_sync[1];
                    rx_countdown <= BAUD_DIV-1;
                    if (rx_bit == 7) rx_state <= RX_STOP;
                    else rx_bit <= rx_bit + 1'b1;
                end
            RX_STOP: if (rx_countdown != 0) rx_countdown <= rx_countdown - 1'b1;
                else begin
                    if (rx_sync[1]) rx_valid <= 1'b1;
                    rx_state <= RX_IDLE;
                end
            default: rx_state <= RX_IDLE;
        endcase
    end

    // UART transmitter, 8 data bits, no parity, one stop bit.
    reg tx_start = 0;
    reg [7:0] tx_data = 0;
    wire tx_busy, tx_done;
    reg [31:0] tx_countdown = 0;
    reg [3:0] tx_bit = 0;
    reg [1:0] tx_state = 0;
    reg tx_line = 1;
    localparam TX_IDLE=0, TX_START=1, TX_DATA=2, TX_STOP=3;
    assign uart_txd = tx_line;
    assign tx_busy = (tx_state != TX_IDLE);
    reg tx_done_reg = 0;
    assign tx_done = tx_done_reg;
    always @(posedge clk) begin
        tx_done_reg <= 1'b0;
        if (tx_start && tx_state == TX_IDLE) begin
            tx_line <= 1'b0; tx_state <= TX_START; tx_countdown <= BAUD_DIV-1;
            tx_bit <= 0;
        end else case (tx_state)
            TX_IDLE: tx_line <= 1'b1;
            TX_START: if (tx_countdown != 0) tx_countdown <= tx_countdown - 1'b1;
                else begin tx_line <= tx_data[0]; tx_bit <= 0; tx_countdown <= BAUD_DIV-1; tx_state <= TX_DATA; end
            TX_DATA: if (tx_countdown != 0) tx_countdown <= tx_countdown - 1'b1;
                else if (tx_bit == 7) begin tx_line <= 1'b1; tx_countdown <= BAUD_DIV-1; tx_state <= TX_STOP; end
                else begin tx_bit <= tx_bit + 1'b1; tx_line <= tx_data[tx_bit+1'b1]; tx_countdown <= BAUD_DIV-1; end
            TX_STOP: if (tx_countdown != 0) tx_countdown <= tx_countdown - 1'b1;
                else begin tx_line <= 1'b1; tx_state <= TX_IDLE; tx_done_reg <= 1'b1; end
            default: begin tx_line <= 1'b1; tx_state <= TX_IDLE; end
        endcase
    end

    function [15:0] crc_byte;
        input [15:0] crc_in;
        input [7:0] data;
        integer k;
        reg [15:0] c;
        begin
            c = crc_in ^ {data,8'h00};
            for (k=0;k<8;k=k+1) c = c[15] ? ((c << 1) ^ 16'h1021) : (c << 1);
            crc_byte = c;
        end
    endfunction

    reg [7:0] rx_frame [0:14];
    reg [3:0] rx_index = 0;
    reg [1:0] frame_state = 0;
    localparam FR_SYNC1=0, FR_SYNC2=1, FR_BODY=2;
    reg [31:0] gap_timer = 0;
    reg request_valid = 0;
    reg [7:0] request_opcode = 0;
    reg [31:0] request_id = 0;
    reg [7:0] request_length = 0;
    reg [7:0] request_payload [0:5];
    reg [15:0] request_crc = 0;
    reg [3:0] parse_error = 0;
    reg error_valid = 0;
    reg [15:0] rx_crc = 16'hffff;
    reg [15:0] tx_crc = 16'hffff;
    reg tx_crc_active = 0;
    reg [4:0] tx_crc_index = 0;

    reg [7:0] tx_frame [0:16];
    reg [4:0] tx_length = 0, tx_index = 0;
    reg tx_active = 0, tx_wait_done = 0;
    reg [7:0] tx_byte = 0;
    reg [3:0] response_code = 0;
    reg [7:0] response_extra0 = 0, response_extra1 = 0;
    reg [7:0] response_extra2 = 0, response_extra3 = 0;
    reg [7:0] response_extra4 = 0, response_extra5 = 0;
    reg [2:0] response_extra_count = 0;

    task queue_reply;
        input [7:0] opcode;
        input [31:0] ident;
        input [3:0] code;
        input [2:0] extra_count;
        input [7:0] e0,e1,e2,e3,e4,e5;
        integer j;
        reg [15:0] crc;
        reg [7:0] plen;
        begin
            plen = extra_count + 1'b1;
            tx_frame[0] = 8'hA5; tx_frame[1] = 8'h5A;
            tx_frame[2] = 8'h01; tx_frame[3] = opcode | 8'h80;
            tx_frame[4] = ident[31:24]; tx_frame[5] = ident[23:16];
            tx_frame[6] = ident[15:8]; tx_frame[7] = ident[7:0]; tx_frame[8] = plen;
            tx_frame[9] = {4'b0,code}; tx_frame[10] = e0; tx_frame[11] = e1;
            tx_frame[12] = e2; tx_frame[13] = e3; tx_frame[14] = e4; tx_frame[15] = e5;
            tx_length <= 11 + plen;
            tx_index <= 0;
            tx_crc <= 16'hffff;
            tx_crc_index <= 2;
            tx_crc_active <= 1;
            tx_wait_done <= 0;
        end
    endtask

    // Collect framed packets. CRC or length failures receive explicit errors
    // when a command ID is available; incomplete frames expire after 20 ms.
    always @(posedge clk) begin
        request_valid <= 1'b0;
        error_valid <= 0;
        if (frame_state != FR_SYNC1) begin
            if (gap_timer == CLK_HZ/50) begin
                frame_state <= FR_SYNC1; rx_index <= 0; gap_timer <= 0;
            end else gap_timer <= gap_timer + 1'b1;
        end
        if (rx_valid) begin
            gap_timer <= 0;
            case (frame_state)
                FR_SYNC1: if (rx_data == 8'hA5) frame_state <= FR_SYNC2;
                FR_SYNC2: if (rx_data == 8'h5A) begin frame_state <= FR_BODY; rx_index <= 0; rx_crc <= 16'hffff; end
                    else if (rx_data != 8'hA5) frame_state <= FR_SYNC1;
                FR_BODY: begin
                    if (rx_index < 15) rx_frame[rx_index] <= rx_data;
                    if (rx_index <= 6 || rx_index < 7 + rx_frame[6])
                        rx_crc <= crc_byte(rx_crc, rx_data);
                    if (rx_index == 6 && rx_data > 6) begin
                        frame_state <= FR_SYNC1; rx_index <= 0;
                        request_id <= {rx_frame[2],rx_frame[3],rx_frame[4],rx_frame[5]};
                        request_opcode <= rx_frame[1]; request_length <= rx_data;
                        parse_error <= 4'd2; error_valid <= 1;
                    end else if (rx_index >= 6 && rx_index == 8 + rx_frame[6]) begin
                        frame_state <= FR_SYNC1; rx_index <= 0;
                        parse_error <= 0;
                        request_id <= {rx_frame[2],rx_frame[3],rx_frame[4],rx_frame[5]};
                        request_opcode <= rx_frame[1]; request_length <= rx_frame[6];
                        request_crc <= {rx_frame[7+rx_frame[6]],rx_data};
                        if (rx_frame[0] != 1 || rx_frame[6] > 6) begin
                            parse_error <= 4'd2; error_valid <= 1;
                        end else begin
                            begin : CHECK_CRC
                                if (rx_crc != {rx_frame[7+rx_frame[6]],rx_data}) begin
                                    parse_error <= 4'd1;
                                    error_valid <= 1;
                                end
                                else begin
                                    request_valid <= 1'b1;
                                    request_payload[0] <= rx_frame[7];
                                    request_payload[1] <= rx_frame[8];
                                    request_payload[2] <= rx_frame[9];
                                    request_payload[3] <= rx_frame[10];
                                    request_payload[4] <= rx_frame[11];
                                    request_payload[5] <= rx_frame[12];
                                end
                            end
                        end
                    end else rx_index <= rx_index + 1'b1;
                end
            endcase
        end
    end

    localparam C_IDLE=0, C_WAIT_IDLE=1, C_WAIT_I2C=2, C_WAIT_PATTERN=3, C_WAIT_PHASE=4;
    reg [2:0] control_state = C_IDLE;
    reg [7:0] current_opcode = 0;
    reg [31:0] current_id = 0;
    reg [15:0] current_crc = 0;
    reg [31:0] last_full_id = 0;
    reg [15:0] last_crc = 0;
    reg [3:0] last_code = 0;
    reg have_last = 0;
    reg [1:0] apply_phase = 0;
    reg [31:0] last_pattern_id = 0;
    reg [15:0] last_pattern_crc = 0;
    reg [3:0] last_pattern_code = 0;
    reg have_last_pattern = 0;
    reg [31:0] last_phase_id=0;
    reg [15:0] last_phase_crc=0;
    reg [3:0] last_phase_code=0;
    reg have_last_phase=0;
    reg [15:0] sequence_before = 0;
    reg [31:0] command_timeout = 0;
    reg owner = 0;
    assign i2c_owner = owner;

    // U24 command fields are limited to the board's known mux/device. The
    // write path accepts only the N1 burst at page 3 / 0x0D, followed by the
    // mandatory N1_UPDATE at page 3 / 0x17. Reads are allowed for status.
    always @(posedge clk) begin
        if (tx_crc_active) begin
            if (tx_crc_index == tx_length - 2) begin
                tx_frame[tx_crc_index] = tx_crc[15:8];
                tx_frame[tx_crc_index + 1'b1] = tx_crc[7:0];
                tx_crc_active <= 0;
                tx_active <= 1;
            end else begin
                tx_crc <= crc_byte(tx_crc, tx_frame[tx_crc_index]);
                tx_crc_index <= tx_crc_index + 1'b1;
            end
        end
        pattern_update <= 1'b0;
        phase_update <= 1'b0;
        if (tx_active && !tx_busy && !tx_wait_done) begin
            tx_byte <= tx_frame[tx_index]; tx_data <= tx_frame[tx_index];
            tx_start <= 1'b1; tx_wait_done <= 1'b1;
        end else tx_start <= 1'b0;
        if (tx_done && tx_wait_done) begin
            tx_wait_done <= 1'b0;
            if (tx_index + 1'b1 >= tx_length) tx_active <= 1'b0;
            else tx_index <= tx_index + 1'b1;
        end

        if (error_valid && !tx_active && !tx_crc_active && control_state == C_IDLE) begin
            queue_reply(request_opcode,request_id,parse_error,0,0,0,0,0,0,0);
        end

        case (control_state)
            C_IDLE: if (request_valid && !tx_active && !tx_crc_active) begin
                current_opcode <= request_opcode; current_id <= request_id;
                current_crc <= request_crc; apply_phase <= 0;
                response_code <= 0; response_extra_count <= 0;
                if (((request_opcode == 8'h05 &&
                      request_payload[0] != 0 && request_payload[0] != 8'h80 &&
                      ((request_payload[0][7] && request_payload[0] >= 8'hC0) ||
                       (!request_payload[0][7] && request_payload[0] <= 8'h40))) ||
                     (request_opcode == 8'h06 && !request_payload[0][7])) &&
                    request_length == 1) begin
                    if (have_last_phase && request_id == last_phase_id) begin
                        if (request_crc == last_phase_crc)
                            queue_reply(request_opcode,request_id,last_phase_code,0,0,0,0,0,0,0);
                        else queue_reply(request_opcode,request_id,4'd5,0,0,0,0,0,0,0);
                    end else if (have_last_phase &&
                                 ((request_id-last_phase_id)==0 || (request_id-last_phase_id)>=32'h80000000)) begin
                        queue_reply(request_opcode,request_id,4'd6,0,0,0,0,0,0,0);
                    end else if (!(request_opcode == 8'h06 ? absolute_phase_ready : phase_ready)) begin
                        queue_reply(request_opcode,request_id,4'd7,0,0,0,0,0,0,0);
                    end else begin
                        // Reserve the command ID before issuing the PI request.
                        // If the reply is lost or times out, a retransmission
                        // must not apply the same phase step a second time.
                        have_last_phase <= 1'b1;
                        last_phase_id <= request_id;
                        last_phase_crc <= request_crc;
                        last_phase_code <= 4'd3;
                        phase_absolute <= request_opcode == 8'h06;
                        phase_step <= request_payload[0];
                        phase_update <= 1'b1;
                        control_state <= C_WAIT_PHASE;
                        command_timeout <= 0;
                    end
                end else if (request_opcode == 8'h07 && request_length == 0) begin
                    queue_reply(request_opcode,request_id,0,5,
                        have_last_phase, last_phase_id[31:24],last_phase_id[23:16],
                        last_phase_id[15:8],last_phase_id[7:0],0);
                end else if (request_opcode == 8'h03 && request_length == 0) begin
                    queue_reply(request_opcode,request_id,0,5,
                        have_last, last_full_id[31:24],last_full_id[23:16],
                        last_full_id[15:8],last_full_id[7:0],0);
                end else if (request_opcode == 8'h04 && request_length == 4 &&
                             {request_payload[0],request_payload[1]} != 0 &&
                             {request_payload[2],request_payload[3]} != 0) begin
                    if (pattern_ready !== 1'b1) begin
                        queue_reply(request_opcode,request_id,4'd7,0,0,0,0,0,0,0);
                    end else if (have_last_pattern && request_id == last_pattern_id) begin
                        if (request_crc == last_pattern_crc)
                            queue_reply(request_opcode,request_id,last_pattern_code,0,0,0,0,0,0,0);
                        else queue_reply(request_opcode,request_id,4'd5,0,0,0,0,0,0,0);
                    end else if (have_last_pattern &&
                                 ((request_id-last_pattern_id)==0 ||
                                  (request_id-last_pattern_id)>=32'h80000000)) begin
                        queue_reply(request_opcode,request_id,4'd6,0,0,0,0,0,0,0);
                    end else begin
                        pattern_n_low <= {request_payload[0],request_payload[1]};
                        pattern_n_high <= {request_payload[2],request_payload[3]};
                        pattern_update <= 1'b1;
                        current_opcode <= request_opcode;
                        current_id <= request_id;
                        current_crc <= request_crc;
                        have_last_pattern <= 1'b1;
                        last_pattern_id <= request_id;
                        last_pattern_crc <= request_crc;
                        last_pattern_code <= 4'd3;
                        control_state <= C_WAIT_PATTERN;
                        command_timeout <= 0;
                    end
                end else if (request_opcode == 8'h01 && request_length == 6) begin
                    if (have_last && request_id == last_full_id) begin
                        if (request_crc == last_crc)
                            queue_reply(request_opcode,request_id,last_code,0,0,0,0,0,0,0);
                        else queue_reply(request_opcode,request_id,4'd5,0,0,0,0,0,0,0);
                    end else if (have_last && ((request_id-last_full_id)==0 ||
                                 (request_id-last_full_id)>=32'h80000000)) begin
                        queue_reply(request_opcode,request_id,4'd6,0,0,0,0,0,0,0);
                    end else begin
                        owner <= 1; control_state <= C_WAIT_IDLE; command_timeout <= 0;
                    end
                end else if (request_opcode == 8'h02 && request_length == 5 &&
                             request_payload[0] == 8'h02 && request_payload[1] == 8'h75 &&
                             request_payload[2][7:5] == 0 &&
                             request_payload[4] <= 1) begin
                    owner <= 1; control_state <= C_WAIT_IDLE; command_timeout <= 0;
                end else queue_reply(request_opcode,request_id,4'd2,0,0,0,0,0,0,0);
            end
            C_WAIT_IDLE: begin
                if (command_timeout >= I2C_TIMEOUT_TICKS) begin
                    owner <= 0; control_state <= C_IDLE;
                    if (current_opcode == 8'h01) begin
                        have_last <= 1; last_full_id <= current_id; last_crc <= current_crc;
                        last_code <= 4'd3;
                    end
                    queue_reply(current_opcode,current_id,4'd3,0,0,0,0,0,0,0);
                end else if (!i2c_status[0]) begin
                    sequence_before <= i2c_status[31:16];
                    i2c_command <= 96'b0;
                    i2c_command[31] <= ~i2c_command[31];
                    i2c_command[23:16] <= current_opcode == 8'h01 ? 8'h02 : request_payload[0];
                    i2c_command[14:8] <= current_opcode == 8'h01 ? 7'h75 : request_payload[1][6:0];
                    i2c_command[7:0] <= current_opcode == 8'h01 ?
                        (apply_phase == 0 ? 8'h0D : 8'h17) : request_payload[3];
                    i2c_command[30] <= current_opcode == 8'h01 ? 1'b1 : request_payload[4][0];
                    i2c_command[29:25] <= current_opcode == 8'h01 ? 5'd3 : request_payload[2][4:0];
                    if (current_opcode == 8'h01 && apply_phase == 0) begin
                        i2c_command[15] <= 1'b1; i2c_command[47:40] <= 6;
                        i2c_command[95:48] <= {request_payload[5],request_payload[4],
                            request_payload[3],request_payload[2],request_payload[1],request_payload[0]};
                    end else if (current_opcode == 8'h01) begin
                        i2c_command[15] <= 1'b1; i2c_command[39:32] <= 8'h01;
                    end else i2c_command[24] <= 1'b1;
                    control_state <= C_WAIT_I2C; command_timeout <= 0;
                end else command_timeout <= command_timeout + 1'b1;
            end
            C_WAIT_I2C: begin
                if (command_timeout >= I2C_TIMEOUT_TICKS) begin
                    owner <= 0; control_state <= C_IDLE;
                    if (current_opcode == 8'h01) begin
                        have_last <= 1; last_full_id <= current_id; last_crc <= current_crc;
                        last_code <= 4'd3;
                    end
                    queue_reply(current_opcode,current_id,4'd3,0,0,0,0,0,0,0);
                end else if (i2c_status[31:16] != sequence_before && i2c_status[1] && !i2c_status[0]) begin
                    if (!i2c_status[2] || i2c_status[7:4] != 0) begin
                        owner <= 0; control_state <= C_IDLE;
                        if (current_opcode == 8'h01) begin
                            have_last <= 1; last_full_id <= current_id; last_crc <= current_crc;
                            last_code <= 4'd4;
                        end
                        queue_reply(current_opcode,current_id,4'd4,0,0,0,0,0,0,0);
                    end else if (current_opcode == 8'h02) begin
                        owner <= 0; control_state <= C_IDLE;
                        queue_reply(current_opcode,current_id,0,1,
                            i2c_status[15:8],0,0,0,0,0);
                    end else if (apply_phase == 0) begin
                        apply_phase <= 1; control_state <= C_WAIT_IDLE; command_timeout <= 0;
                    end else begin
                        owner <= 0; control_state <= C_IDLE;
                        have_last <= 1; last_full_id <= current_id; last_crc <= current_crc;
                        last_code <= 0;
                        queue_reply(current_opcode,current_id,0,0,0,0,0,0,0,0);
                    end
                end else command_timeout <= command_timeout + 1'b1;
            end
            C_WAIT_PHASE: begin
                if (phase_applied === 1'b1) begin
                    if (phase_error) begin
                        control_state <= C_IDLE;
                        last_phase_code <= 4'd8;
                        queue_reply(current_opcode,current_id,4'd8,0,0,0,0,0,0,0);
                    end else begin
                    last_phase_code <= 0;
                    control_state <= C_IDLE;
                    queue_reply(current_opcode,current_id,0,0,0,0,0,0,0,0);
                    end
                end else if (command_timeout >= I2C_TIMEOUT_TICKS) begin
                    control_state <= C_IDLE;
                    queue_reply(current_opcode,current_id,4'd3,0,0,0,0,0,0,0);
                end else command_timeout <= command_timeout + 1'b1;
            end
            C_WAIT_PATTERN: begin
                if (pattern_applied === 1'b1) begin
                    control_state <= C_IDLE;
                    last_pattern_code <= 0;
                    queue_reply(current_opcode,current_id,0,0,0,0,0,0,0,0);
                end else if (command_timeout >= I2C_TIMEOUT_TICKS) begin
                    control_state <= C_IDLE;
                    last_pattern_code <= 4'd3;
                    queue_reply(current_opcode,current_id,4'd3,0,0,0,0,0,0,0);
                end else command_timeout <= command_timeout + 1'b1;
            end
            default: begin owner <= 0; control_state <= C_IDLE; end
        endcase
    end
endmodule

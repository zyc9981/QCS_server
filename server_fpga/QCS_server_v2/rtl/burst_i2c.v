// 100 MHz control clock, approximately 80 kHz I2C without stretching.
// command[95:0]: bit31 request toggle; bit24 read register; [23:16] mux mask;
// [14:8] target 7-bit address; [7:0] register pointer.
// bit30 select Si5341 page before reading; [29:25] page 0..31.
// bit15 write; [39:32] single-byte data. For a burst write, [47:40]
// contains 1..6 data bytes and [95:48] contains byte 0 in [55:48], etc.
// status: [31:16] completion counter; [15:8] read byte;
// [7:4] error (1=NACK, 2=bus not idle, 3=SCL timeout);
// bit2 success; bit1 completion valid; bit0 busy.
module burst_i2c #(
    parameter QUARTER_TICKS = 250,
    parameter STRETCH_TICKS = 1000000
)(input wire clk, input wire [95:0] command,
  input wire [1:0] bus_in, output reg [1:0] bus_release = 2'b11,
  output wire [31:0] status, output reg write_stop_ok = 1'b0);
    reg seen = 0, busy = 0, valid = 0, success = 0;
    reg [15:0] sequence_count = 0;
    reg [7:0] read_data = 0, mux_mask = 0, pointer = 0;
    reg [6:0] address = 0;
    reg read_mode = 0, page_mode = 0, write_mode = 0;
    reg [7:0] write_data = 0;
    reg [3:0] burst_length = 0, burst_index = 0;
    reg [47:0] burst_payload = 0;
    reg [4:0] page_number = 0;
    reg [3:0] error_code = 0;
    assign status = {sequence_count,read_data,error_code,1'b0,success,valid,busy};

    localparam IDLE=0, START_A=1, START_B=2, START_C=3,
        SEND_A=4, SEND_B=5, SEND_C=6, SEND_D=7,
        ACK_A=8, ACK_B=9, ACK_C=10, ACK_D=11,
        READ_A=12, READ_B=13, READ_C=14, READ_D=15,
        NACK_A=16, NACK_B=17, NACK_C=18, NACK_D=19,
        STOP_A=20, STOP_B=21, STOP_C=22, STOP_D=23;
    reg [4:0] state = IDLE, pc = 0;
    reg [7:0] tx_byte = 0;
    reg [2:0] bit_index = 7;
    reg [31:0] divider = 0, stretch = 0;
    wire tick = divider == QUARTER_TICKS-1;
    wire waiting_high = state==SEND_B || state==ACK_B ||
        state==READ_B || state==NACK_B || state==STOP_B || state==START_A;

    always @(posedge clk) begin
        write_stop_ok <= 1'b0;
        if (tick) divider <= 0; else divider <= divider + 1;
        // Count real control-clock cycles while a released SCL stays low.
        if (busy && waiting_high && bus_release[0] && !bus_in[0]) begin
            if (stretch == STRETCH_TICKS-1) begin
                bus_release <= 2'b11;
                state <= IDLE; busy <= 0; valid <= 1; success <= 0;
                error_code <= 3; sequence_count <= sequence_count + 1;
                stretch <= 0;
            end else stretch <= stretch + 1;
        end else stretch <= 0;

        // Do not execute another state transition on the timeout cycle.
        if (tick && !(busy && waiting_high && bus_release[0] &&
                       !bus_in[0] && stretch==STRETCH_TICKS-1)) begin
            if (!busy) begin
                if (command[31] != seen) begin
                    seen <= command[31];
                    if (command[47:40] > 6 ||
                        (command[47:40] != 0 && (!command[15] || command[24]))) begin
                        // Reject malformed burst requests without touching I2C.
                        valid <= 1; success <= 0; error_code <= 4;
                        sequence_count <= sequence_count + 1;
                    end else begin
                        mux_mask <= command[23:16]; address <= command[14:8];
                        pointer <= command[7:0]; read_mode <= command[24];
                        page_mode <= command[30] && (command[24] || command[15]);
                        write_mode <= command[15];
                        burst_length <= command[47:40]; burst_index <= 0;
                        burst_payload <= command[95:48];
                        write_data <= command[47:40] != 0 ? command[55:48] : command[39:32];
                        page_number <= command[29:25];
                        valid <= 0; success <= 0; error_code <= 0; read_data <= 0;
                        busy <= 1; pc <= 0; state <= IDLE;
                    end
                end
            end else case (state)
                IDLE: begin
                    case (pc)
                        0,4,7,11,17: begin bus_release<=3; state<=START_A; end
                        1,12: begin tx_byte<=8'hE0; bit_index<=7; state<=SEND_A; end
                        2: begin tx_byte<=mux_mask; bit_index<=7; state<=SEND_A; end
                        5,18: begin tx_byte<={address,1'b0}; bit_index<=7; state<=SEND_A; end
                        19: begin tx_byte<=8'h01; bit_index<=7; state<=SEND_A; end
                        20: begin tx_byte<={3'b000,page_number}; bit_index<=7; state<=SEND_A; end
                        6: begin tx_byte<=pointer; bit_index<=7; state<=SEND_A; end
                        8: begin tx_byte<={address,1'b1}; bit_index<=7; state<=SEND_A; end
                        9: begin bit_index<=7; state<=READ_A; end
                        13: begin tx_byte<=0; bit_index<=7; state<=SEND_A; end
                        22: begin tx_byte<=write_data; bit_index<=7; state<=SEND_A; end
                        3,10,14,15,21,23: begin bus_release<=0; state<=STOP_A; end
                        default: begin
                            bus_release<=3; busy<=0; valid<=1;
                            success<=error_code==0;
                            sequence_count<=sequence_count+1;
                        end
                    endcase
                end
                START_A: if (bus_in[0]) begin
                    if (!bus_in[1]) begin
                        error_code<=2; bus_release<=3; pc<=16; state<=IDLE;
                    end else begin bus_release<=1; state<=START_B; end
                end
                START_B: begin bus_release<=0; state<=START_C; end
                START_C: begin pc<=pc+1; state<=IDLE; end
                SEND_A: begin bus_release<={tx_byte[bit_index],1'b0}; state<=SEND_B; end
                SEND_B: begin
                    bus_release[0]<=1;
                    if (bus_release[0] && bus_in[0]) state<=SEND_C;
                end
                SEND_C: state<=SEND_D;
                SEND_D: begin
                    bus_release[0]<=0;
                    if (bit_index==0) state<=ACK_A;
                    else begin bit_index<=bit_index-1; state<=SEND_A; end
                end
                ACK_A: begin bus_release<=2; state<=ACK_B; end
                ACK_B: begin
                    bus_release[0]<=1;
                    if (bus_release[0] && bus_in[0]) state<=ACK_C;
                end
                ACK_C: begin
                    if (bus_in[1]) begin
                        if (error_code==0) error_code<=1;
                        // Stop the target transaction, then restore mux to zero.
                        if ((pc>=12 && pc<=14) || pc<=2) pc<=15; else pc<=10;
                    end else if (pc==22 && burst_length!=0 && burst_index+1<burst_length) begin
                        burst_index <= burst_index + 1'b1;
                        write_data <= burst_payload[(burst_index+1)*8 +: 8];
                        pc <= 22;
                    end else if (pc==5 && !read_mode && !write_mode) pc<=10;
                    else if (pc==6 && write_mode) pc<=22;
                    else pc<=pc+1;
                    state<=ACK_D;
                end
                ACK_D: begin bus_release<=2; state<=IDLE; end
                READ_A: begin bus_release<=2; state<=READ_B; end
                READ_B: begin
                    bus_release[0]<=1;
                    if (bus_release[0] && bus_in[0]) state<=READ_C;
                end
                READ_C: begin read_data[bit_index]<=bus_in[1]; state<=READ_D; end
                READ_D: begin
                    bus_release[0]<=0;
                    if (bit_index==0) state<=NACK_A;
                    else begin bit_index<=bit_index-1; state<=READ_A; end
                end
                NACK_A: begin bus_release<=2; state<=NACK_B; end
                NACK_B: begin
                    bus_release[0]<=1;
                    if (bus_release[0] && bus_in[0]) state<=NACK_C;
                end
                NACK_C: state<=NACK_D;
                NACK_D: begin bus_release<=2; pc<=10; state<=IDLE; end
                STOP_A: begin bus_release<=0; state<=STOP_B; end
                STOP_B: begin
                    bus_release<=1;
                    if (bus_release[0] && bus_in[0]) state<=STOP_C;
                end
                STOP_C: begin
                    bus_release<=3; state<=STOP_D;
                    if (pc==23 && error_code==0) write_stop_ok<=1'b1;
                end
                STOP_D: begin
                    if (pc==15) pc<=16;
                    else if (pc==3 && page_mode) pc<=17;
                    else if (pc==21) pc<=4;
                    else if (pc==23) pc<=11;
                    else pc<=pc+1;
                    state<=IDLE;
                end
                default: begin bus_release<=3; state<=IDLE; pc<=16; error_code<=2; end
            endcase
        end
    end
endmodule

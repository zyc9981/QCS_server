// Generates continuous 0^N_LOW 1^N_HIGH NRZ data for a GTY TXDATA bus.
// Per-bit phase state keeps each output bit's next-state arithmetic parallel,
// avoiding a long 128-bit serial carry chain in the TX user-clock domain.
module raw_pattern_word #(
    parameter integer DATA_WIDTH = 128,
    parameter integer COUNT_WIDTH = 16
)(
    input wire clk,
    input wire rst,
    input wire config_valid,
    input wire [COUNT_WIDTH-1:0] config_n_low,
    input wire [COUNT_WIDTH-1:0] config_n_high,
    output reg config_done = 1'b0,
    output reg [DATA_WIDTH-1:0] tx_data = {DATA_WIDTH{1'b0}},
    output reg [COUNT_WIDTH-1:0] active_n_low = {{(COUNT_WIDTH-1){1'b0}},1'b1},
    output reg [COUNT_WIDTH-1:0] active_n_high = {{(COUNT_WIDTH-1){1'b0}},1'b1}
);
    localparam integer PHASE_WIDTH = COUNT_WIDTH + 1;
    localparam integer SUM_WIDTH = PHASE_WIDTH + 1;

    localparam [1:0] PREP_IDLE = 2'd0;
    localparam [1:0] PREP_REMAINDER = 2'd1;
    localparam [1:0] PREP_PHASES = 2'd2;

    reg active_bank = 1'b0;
    reg [1:0] prep_state = PREP_IDLE;
    reg [PHASE_WIDTH-1:0] active_period = 2;
    reg [PHASE_WIDTH-1:0] active_advance = 0;
    reg [COUNT_WIDTH-1:0] candidate_low = 1;
    reg [COUNT_WIDTH-1:0] candidate_high = 1;
    reg [PHASE_WIDTH-1:0] candidate_period = 2;
    reg [PHASE_WIDTH-1:0] remainder_work = 0;
    reg [PHASE_WIDTH-1:0] phase_work = 0;
    reg [PHASE_WIDTH-1:0] prep_index = 0;

    reg [PHASE_WIDTH-1:0] phase_bank0 [0:DATA_WIDTH-1];
    reg [PHASE_WIDTH-1:0] phase_bank1 [0:DATA_WIDTH-1];

    wire [SUM_WIDTH-1:0] next_sum0 [0:DATA_WIDTH-1];
    wire [SUM_WIDTH-1:0] next_sum1 [0:DATA_WIDTH-1];
    wire [SUM_WIDTH-1:0] reduced_sum0 [0:DATA_WIDTH-1];
    wire [SUM_WIDTH-1:0] reduced_sum1 [0:DATA_WIDTH-1];
    wire [PHASE_WIDTH-1:0] next_phase0 [0:DATA_WIDTH-1];
    wire [PHASE_WIDTH-1:0] next_phase1 [0:DATA_WIDTH-1];

    genvar bit_index;
    generate
        for (bit_index = 0; bit_index < DATA_WIDTH; bit_index = bit_index + 1) begin : gen_phase
            assign next_sum0[bit_index] =
                {1'b0, phase_bank0[bit_index]} + {1'b0, active_advance};
            assign next_sum1[bit_index] =
                {1'b0, phase_bank1[bit_index]} + {1'b0, active_advance};
            assign reduced_sum0[bit_index] =
                next_sum0[bit_index] - {1'b0, active_period};
            assign reduced_sum1[bit_index] =
                next_sum1[bit_index] - {1'b0, active_period};
            assign next_phase0[bit_index] =
                (next_sum0[bit_index] >= {1'b0, active_period}) ?
                reduced_sum0[bit_index][PHASE_WIDTH-1:0] :
                next_sum0[bit_index][PHASE_WIDTH-1:0];
            assign next_phase1[bit_index] =
                (next_sum1[bit_index] >= {1'b0, active_period}) ?
                reduced_sum1[bit_index][PHASE_WIDTH-1:0] :
                next_sum1[bit_index][PHASE_WIDTH-1:0];

            // Update every active per-bit phase in parallel. While a new
            // pattern is prepared, its phase bank is filled one entry/cycle;
            // the current pattern continues uninterrupted until the swap.
            always @(posedge clk) begin
                if (rst) begin
                    phase_bank0[bit_index] <= bit_index % 2;
                    phase_bank1[bit_index] <= 0;
                    tx_data[bit_index] <= bit_index % 2;
                end else begin
                    if (!active_bank) begin
                        phase_bank0[bit_index] <= next_phase0[bit_index];
                        tx_data[bit_index] <= (phase_bank0[bit_index] >= active_n_low);
                    end else begin
                        phase_bank1[bit_index] <= next_phase1[bit_index];
                        tx_data[bit_index] <= (phase_bank1[bit_index] >= active_n_low);
                    end

                    if (prep_state == PREP_PHASES && prep_index == bit_index) begin
                        if (!active_bank)
                            phase_bank1[bit_index] <= phase_work;
                        else
                            phase_bank0[bit_index] <= phase_work;
                    end
                end
            end
        end
    endgenerate

    // The prep FSM computes DATA_WIDTH modulo the new period by repeated
    // subtraction, then seeds the inactive phase bank. This work is off the
    // per-word data path; the old pattern keeps streaming until atomic swap.
    always @(posedge clk) begin
        if (rst) begin
            config_done <= 1'b0;
            active_bank <= 1'b0;
            active_period <= 2;
            active_advance <= 0;
            active_n_low <= 1;
            active_n_high <= 1;
            candidate_low <= 1;
            candidate_high <= 1;
            candidate_period <= 2;
            remainder_work <= 0;
            phase_work <= 0;
            prep_index <= 0;
            prep_state <= PREP_IDLE;
        end else begin
            config_done <= 1'b0;
            case (prep_state)
                PREP_IDLE: begin
                    if (config_valid) begin
                        if (config_n_low == 0 || config_n_high == 0) begin
                            config_done <= 1'b1;
                        end else begin
                            candidate_low <= config_n_low;
                            candidate_high <= config_n_high;
                            candidate_period <= {1'b0, config_n_low} +
                                                {1'b0, config_n_high};
                            remainder_work <= DATA_WIDTH;
                            phase_work <= 0;
                            prep_index <= 0;
                            prep_state <= PREP_REMAINDER;
                        end
                    end
                end

                PREP_REMAINDER: begin
                    if (remainder_work >= candidate_period) begin
                        remainder_work <= remainder_work - candidate_period;
                    end else begin
                        active_advance <= remainder_work;
                        phase_work <= 0;
                        prep_index <= 0;
                        prep_state <= PREP_PHASES;
                    end
                end

                PREP_PHASES: begin
                    if (prep_index == DATA_WIDTH-1) begin
                        active_n_low <= candidate_low;
                        active_n_high <= candidate_high;
                        active_period <= candidate_period;
                        active_bank <= ~active_bank;
                        prep_state <= PREP_IDLE;
                        config_done <= 1'b1;
                    end else begin
                        prep_index <= prep_index + 1'b1;
                        if (phase_work == candidate_period-1'b1)
                            phase_work <= 0;
                        else
                            phase_work <= phase_work + 1'b1;
                    end
                end

                default: prep_state <= PREP_IDLE;
            endcase
        end
    end
endmodule

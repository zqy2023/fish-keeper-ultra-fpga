// One externally powered DS18B20 using the Dallas 1-Wire standard-speed bus.
// All state, fresh-sample pulses and data are synchronous to the board clock.
module ds18b20 #(
    parameter integer CLK_HZ = 50_000_000,
    parameter integer CONVERSION_US = 750_000,
    parameter integer SAMPLE_PAUSE_US = 100_000
) (
    input  wire        sys_clk,
    input  wire        sys_rst_n,
    inout  wire        dq,
    output reg  [19:0] temp_data,
    output reg         sign,
    output reg         sample_valid,
    output reg         sample_error
);
    localparam integer CLOCKS_PER_US = (CLK_HZ < 1_000_000) ? 1 : (CLK_HZ / 1_000_000);
    localparam integer DIV_WIDTH = (CLOCKS_PER_US > 1) ? $clog2(CLOCKS_PER_US) : 1;
    localparam integer WAIT_LENGTH = (CONVERSION_US > SAMPLE_PAUSE_US) ? CONVERSION_US : SAMPLE_PAUSE_US;
    localparam integer TIMER_WIDTH = (WAIT_LENGTH >= 1000) ? $clog2(WAIT_LENGTH + 1) : 10;

    localparam [2:0] RESET_BUS = 3'd0, WRITE_SLOT = 3'd1, CONVERT_WAIT = 3'd2,
                     READ_SLOT = 3'd3, CHECK_DATA = 3'd4, PAUSE = 3'd5;
    reg [2:0] state;
    reg [DIV_WIDTH-1:0] us_divider;
    reg [TIMER_WIDTH-1:0] elapsed;
    reg [7:0] command;
    reg [2:0] bit_index;
    reg [3:0] byte_index;
    reg [71:0] scratchpad;
    reg [7:0] crc;
    reg reading, skip_rom, presence;
    (* async_reg = "true" *) reg dq_meta, dq_sync;

    wire tick_us = us_divider == CLOCKS_PER_US - 1;
    wire drive_low = (state == RESET_BUS && elapsed < 500)
                  || (state == WRITE_SLOT && elapsed < (command[bit_index] ? 6 : 65))
                  || (state == READ_SLOT && elapsed < 6);
    assign dq = sys_rst_n && drive_low ? 1'b0 : 1'bz;

    wire signed [15:0] raw_temp = scratchpad[15:0];
    wire [15:0] abs_raw = raw_temp[15] ? (~raw_temp + 16'd1) : raw_temp;
    wire [18:0] scaled_temp = abs_raw * 3'd5;
    wire [6:0] scratchpad_bit = {byte_index, bit_index};

    always @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            dq_meta <= 1'b1;
            dq_sync <= 1'b1;
            us_divider <= 0;
        end else begin
            dq_meta <= dq;
            dq_sync <= dq_meta;
            if (tick_us)
                us_divider <= 0;
            else
                us_divider <= us_divider + 1'b1;
        end
    end

    always @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            state <= PAUSE;
            elapsed <= 0;
            command <= 0;
            bit_index <= 0;
            byte_index <= 0;
            scratchpad <= 0;
            crc <= 0;
            reading <= 1'b0;
            skip_rom <= 1'b0;
            presence <= 1'b0;
            temp_data <= 0;
            sign <= 1'b0;
            sample_valid <= 1'b0;
            sample_error <= 1'b0;
        end else begin
            sample_valid <= 1'b0;
            sample_error <= 1'b0;
            if (tick_us) begin
                elapsed <= elapsed + 1'b1;
                case (state)
                    RESET_BUS: begin
                        if (elapsed == 569)
                            presence <= !dq_sync;
                        if (elapsed == 979) begin
                            elapsed <= 0;
                            // Presence is low in its time window and released at recovery.
                            if (presence && dq_sync) begin
                                command <= 8'hcc;
                                skip_rom <= 1'b1;
                                bit_index <= 0;
                                state <= WRITE_SLOT;
                            end else begin
                                sample_error <= 1'b1;
                                state <= PAUSE;
                            end
                        end
                    end
                    WRITE_SLOT: begin
                        if (elapsed == 74) begin
                            elapsed <= 0;
                            bit_index <= bit_index + 1'b1;
                            if (bit_index == 7) begin
                                if (skip_rom) begin
                                    command <= reading ? 8'hbe : 8'h44;
                                    skip_rom <= 1'b0;
                                end else if (reading) begin
                                    byte_index <= 0;
                                    crc <= 0;
                                    scratchpad <= 0;
                                    state <= READ_SLOT;
                                end else begin
                                    state <= CONVERT_WAIT;
                                end
                            end
                        end
                    end
                    CONVERT_WAIT: begin
                        if (elapsed == CONVERSION_US - 1) begin
                            elapsed <= 0;
                            reading <= 1'b1;
                            presence <= 1'b0;
                            state <= RESET_BUS;
                        end
                    end
                    READ_SLOT: begin
                        if (elapsed == 14) begin
                            scratchpad[scratchpad_bit] <= dq_sync;
                            if (byte_index < 8)
                                crc <= (crc >> 1) ^ ((crc[0] ^ dq_sync) ? 8'h8c : 8'h00);
                        end
                        if (elapsed == 74) begin
                            elapsed <= 0;
                            bit_index <= bit_index + 1'b1;
                            if (bit_index == 7) begin
                                byte_index <= byte_index + 1'b1;
                                if (byte_index == 8)
                                    state <= CHECK_DATA;
                            end
                        end
                    end
                    CHECK_DATA: begin
                        // The reserved scratchpad bytes also reject a stuck-low all-zero read,
                        // which by itself has a valid zero CRC.
                        if (crc == scratchpad[71:64] && scratchpad[47:40] == 8'hff
                            && scratchpad[63:56] == 8'h10
                            && raw_temp >= -16'sd880 && raw_temp <= 16'sd2000) begin
                            temp_data <= {4'b0000, scaled_temp[18:3]};
                            sign <= raw_temp[15];
                            sample_valid <= 1'b1;
                        end else begin
                            sample_error <= 1'b1;
                        end
                        elapsed <= 0;
                        state <= PAUSE;
                    end
                    PAUSE: begin
                        if (elapsed == SAMPLE_PAUSE_US - 1) begin
                            elapsed <= 0;
                            reading <= 1'b0;
                            presence <= 1'b0;
                            state <= RESET_BUS;
                        end
                    end
                    default: begin
                        state <= PAUSE;
                        elapsed <= 0;
                    end
                endcase
            end
        end
    end
endmodule

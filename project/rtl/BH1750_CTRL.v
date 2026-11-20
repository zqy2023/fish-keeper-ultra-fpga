// BH1750 high-resolution one-shot measurements. The I2C engine uses open-drain
// wiring, checks ACKs, bounds stuck buses and exposes only completed conversions.
module BH1750_CTRL #(
    parameter integer CLK_HZ = 50_000_000,
    parameter integer I2C_HZ = 100_000,
    parameter integer CONVERSION_MS = 180,
    parameter [6:0] SLAVE_ADDR = 7'h23,
    parameter [7:0] MODE = 8'h20
) (
    input  wire        clk,
    input  wire        rst_n,
    output wire        rx232_tx,
    output reg  [15:0] guang,
    inout  wire        scl,
    inout  wire        sda,
    output reg         sample_valid,
    output reg         sample_error
);
    localparam integer CYCLES_PER_MS = (CLK_HZ < 1000) ? 1 : CLK_HZ / 1000;
    localparam integer CONVERSION_CYCLES = CYCLES_PER_MS * CONVERSION_MS;
    localparam integer PAUSE_CYCLES = CYCLES_PER_MS * 50;
    localparam integer TIMER_MAX = (CONVERSION_CYCLES > PAUSE_CYCLES) ? CONVERSION_CYCLES : PAUSE_CYCLES;
    localparam integer TIMER_WIDTH = (TIMER_MAX > 1) ? $clog2(TIMER_MAX) : 1;
    localparam [2:0] POWER_START = 3'd0, POWER_WAIT = 3'd1, MODE_START = 3'd2,
                     MODE_WAIT = 3'd3, CONVERT = 3'd4, READ_START = 3'd5,
                     READ_WAIT = 3'd6, PAUSE = 3'd7;

    reg [2:0] state;
    reg [TIMER_WIDTH-1:0] timer;
    reg start, read_word;
    reg [7:0] command;
    wire done, success;
    wire [15:0] raw_word;
    wire [18:0] lux_times_six = raw_word * 3'd5;

    bh1750_i2c_transaction #(.CLK_HZ(CLK_HZ), .I2C_HZ(I2C_HZ), .SLAVE_ADDR(SLAVE_ADDR))
    i2c (.clk(clk), .rst_n(rst_n), .start(start), .read_word(read_word), .command(command),
         .scl(scl), .sda(sda), .done(done), .success(success), .word(raw_word));

    // Preserve the legacy two-byte diagnostic (most significant byte first).
    uart_byte_tx uart_debug (
        .Clk(clk), .Rst(rst_n), .data_byte(guang), .send_en(sample_valid),
        .baud_set(3'd0), .Rs232_Tx(rx232_tx), .Tx_Done(), .uart_state()
    );

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= POWER_START;
            timer <= 0;
            start <= 0;
            read_word <= 0;
            command <= 0;
            guang <= 0;
            sample_valid <= 0;
            sample_error <= 0;
        end else begin
            start <= 1'b0;
            sample_valid <= 1'b0;
            sample_error <= 1'b0;
            case (state)
                POWER_START: begin
                    command <= 8'h01;
                    read_word <= 1'b0;
                    start <= 1'b1;
                    state <= POWER_WAIT;
                end
                POWER_WAIT: begin
                    if (done) begin
                        sample_error <= !success;
                        state <= success ? MODE_START : PAUSE;
                    end
                end
                MODE_START: begin
                    command <= MODE;
                    read_word <= 1'b0;
                    start <= 1'b1;
                    state <= MODE_WAIT;
                end
                MODE_WAIT: begin
                    if (done) begin
                        timer <= 0;
                        sample_error <= !success;
                        state <= success ? CONVERT : PAUSE;
                    end
                end
                CONVERT: begin
                    if (timer == CONVERSION_CYCLES - 1) begin
                        timer <= 0;
                        state <= READ_START;
                    end else begin
                        timer <= timer + 1'b1;
                    end
                end
                READ_START: begin
                    read_word <= 1'b1;
                    start <= 1'b1;
                    state <= READ_WAIT;
                end
                READ_WAIT: begin
                    if (done) begin
                        if (success) begin
                            // In H1 mode with default MTreg, lux = raw / 1.2.
                            guang <= lux_times_six / 3'd6;
                            sample_valid <= 1'b1;
                        end else begin
                            sample_error <= 1'b1;
                        end
                        timer <= 0;
                        state <= PAUSE;
                    end
                end
                PAUSE: begin
                    if (timer == PAUSE_CYCLES - 1) begin
                        timer <= 0;
                        state <= POWER_START;
                    end else begin
                        timer <= timer + 1'b1;
                    end
                end
                default: begin
                    timer <= 0;
                    state <= PAUSE;
                end
            endcase
        end
    end
endmodule

module bh1750_i2c_transaction #(
    parameter integer CLK_HZ = 50_000_000,
    parameter integer I2C_HZ = 100_000,
    parameter [6:0] SLAVE_ADDR = 7'h23
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,
    input  wire        read_word,
    input  wire [7:0]  command,
    inout  wire        scl,
    inout  wire        sda,
    output reg         done,
    output reg         success,
    output reg  [15:0] word
);
    localparam integer QUARTER = (CLK_HZ / (4 * I2C_HZ) < 1) ? 1 : CLK_HZ / (4 * I2C_HZ);
    localparam integer DIV_WIDTH = (QUARTER > 1) ? $clog2(QUARTER) : 1;
    localparam [3:0] IDLE = 4'd0, START_IDLE = 4'd1, START_HOLD = 4'd2, START_LOW = 4'd3,
                     BIT_LOW = 4'd4, BIT_HIGH_WAIT = 4'd5, BIT_HIGH = 4'd6, BIT_FALL = 4'd7,
                     STOP_LOW = 4'd8, STOP_HIGH_WAIT = 4'd9, STOP_HIGH = 4'd10,
                     STOP_RELEASE = 4'd11, FAIL_RELEASE = 4'd12;

    reg [3:0] state;
    reg [DIV_WIDTH-1:0] divider;
    reg [7:0] stretch_count;
    reg do_read;
    reg [7:0] cmd;
    reg [1:0] byte_index;
    reg [3:0] bit_index;
    reg captured;
    (* async_reg = "true" *) reg scl_meta, scl_sync, sda_meta, sda_sync;

    wire quarter_tick = divider == QUARTER - 1;
    wire receiving = do_read && byte_index != 0;
    wire [7:0] tx_byte = byte_index == 0 ? {SLAVE_ADDR, do_read} : cmd;
    wire [2:0] msb_bit = 3'd7 - bit_index[2:0];
    wire data_low = receiving ?
        (bit_index == 8 && byte_index == 1) :
        (bit_index < 8 && !tx_byte[msb_bit]);

    // Both wires are released for high level. Never actively drive a logic one.
    wire scl_drive_low = state == START_LOW || state == BIT_LOW
                      || state == BIT_FALL || state == STOP_LOW;
    wire sda_drive_low = state == START_HOLD || state == START_LOW
                      || ((state == BIT_LOW || state == BIT_HIGH_WAIT ||
                           state == BIT_HIGH || state == BIT_FALL) && data_low)
                      || state == STOP_LOW || state == STOP_HIGH_WAIT || state == STOP_HIGH;
    assign scl = rst_n && scl_drive_low ? 1'b0 : 1'bz;
    assign sda = rst_n && sda_drive_low ? 1'b0 : 1'bz;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            scl_meta <= 1'b1;
            scl_sync <= 1'b1;
            sda_meta <= 1'b1;
            sda_sync <= 1'b1;
            divider <= 0;
        end else begin
            scl_meta <= scl;
            scl_sync <= scl_meta;
            sda_meta <= sda;
            sda_sync <= sda_meta;
            if (quarter_tick)
                divider <= 0;
            else
                divider <= divider + 1'b1;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            stretch_count <= 0;
            do_read <= 0;
            cmd <= 0;
            byte_index <= 0;
            bit_index <= 0;
            captured <= 0;
            done <= 0;
            success <= 0;
            word <= 0;
        end else begin
            done <= 1'b0;
            if (state == IDLE) begin
                if (start) begin
                    do_read <= read_word;
                    cmd <= command;
                    byte_index <= 0;
                    bit_index <= 0;
                    word <= 0;
                    success <= 1'b1;
                    stretch_count <= 0;
                    state <= START_IDLE;
                end
            end else if (quarter_tick) begin
                case (state)
                    START_IDLE, BIT_HIGH_WAIT, STOP_HIGH_WAIT: begin
                        // A stuck line or unlimited clock stretching cannot hang the controller.
                        if (scl_sync && (state != START_IDLE || sda_sync)) begin
                            stretch_count <= 0;
                            case (state)
                                START_IDLE: state <= START_HOLD;
                                BIT_HIGH_WAIT: state <= BIT_HIGH;
                                default: state <= STOP_HIGH;
                            endcase
                        end else if (stretch_count == 8'hff) begin
                            success <= 1'b0;
                            state <= FAIL_RELEASE;
                        end else begin
                            stretch_count <= stretch_count + 1'b1;
                        end
                    end
                    START_HOLD: state <= START_LOW;
                    START_LOW: state <= BIT_LOW;
                    BIT_LOW: state <= BIT_HIGH_WAIT;
                    BIT_HIGH: begin
                        captured <= sda_sync;
                        if (receiving && bit_index < 8)
                            word <= {word[14:0], sda_sync};
                        state <= BIT_FALL;
                    end
                    BIT_FALL: begin
                        if (bit_index < 8) begin
                            bit_index <= bit_index + 1'b1;
                            state <= BIT_LOW;
                        end else if (!receiving && captured) begin
                            success <= 1'b0;
                            state <= STOP_LOW;
                        end else if ((!do_read && byte_index == 1) || (do_read && byte_index == 2)) begin
                            state <= STOP_LOW;
                        end else begin
                            byte_index <= byte_index + 1'b1;
                            bit_index <= 0;
                            state <= BIT_LOW;
                        end
                    end
                    STOP_LOW: state <= STOP_HIGH_WAIT;
                    STOP_HIGH: state <= STOP_RELEASE;
                    STOP_RELEASE: begin
                        if (sda_sync && scl_sync) begin
                            done <= 1'b1;
                            state <= IDLE;
                        end else if (stretch_count == 8'hff) begin
                            success <= 1'b0;
                            state <= FAIL_RELEASE;
                        end else begin
                            stretch_count <= stretch_count + 1'b1;
                        end
                    end
                    FAIL_RELEASE: begin
                        done <= 1'b1;
                        state <= IDLE;
                    end
                    default: begin
                        success <= 1'b0;
                        state <= FAIL_RELEASE;
                    end
                endcase
            end
        end
    end
endmodule

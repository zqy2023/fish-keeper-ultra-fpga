module fpga_oled_clock_top #(
    parameter integer CLK_HZ = 50_000_000,
    parameter integer HEAT_MAX_SECONDS = 60,
    parameter integer PUMP_MAX_SECONDS = 15,
    parameter integer WATER_DEBOUNCE_MS = 50,
    parameter integer TEMP_STALE_MS = 3000,
    parameter integer LIGHT_STALE_MS = 3000,
    parameter integer LIGHT_CONVERSION_MS = 180,
    parameter integer LIGHT_I2C_HZ = 100_000,
    parameter integer TEMP_CONVERSION_US = 750_000,
    parameter integer TEMP_SAMPLE_PAUSE_US = 100_000
) (
    input  wire sys_clk,
    input  wire sys_rst_n,
    input  wire on_key,
    input  wire text_key,
    input  wire water,
    output wire ctrl_led,
    output wire ctrl_re,
    output wire ctrl_water,
    output wire rx232_tx,
    inout  wire scl_bh,
    output wire oled_clk,
    output wire oled_mosi,
    output wire oled_res,
    output wire oled_dc,
    inout  wire sda_bh,
    inout  wire dq
);
    // Reset asserts immediately and releases to the FPGA logic over two clock edges.
    (* async_reg = "true" *) reg [1:0] reset_sync;
    wire core_rst_n = reset_sync[1];
    always @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n)
            reset_sync <= 2'b00;
        else
            reset_sync <= {reset_sync[0], 1'b1};
    end

    wire [19:0] raw_temperature;
    wire negative_temperature, temperature_valid, light_valid;
    wire temperature_error, light_error;
    wire temp_fresh, light_fresh;
    wire [15:0] light_lux;
    wire [15:0] aquarium_temperature = negative_temperature ? 16'hffff : raw_temperature[15:0];
    wire [15:0] display_temperature = temp_fresh ? aquarium_temperature : 16'd0;
    wire [15:0] display_light = light_fresh ? light_lux : 16'd0;

    ds18b20 #(.CLK_HZ(CLK_HZ), .CONVERSION_US(TEMP_CONVERSION_US),
              .SAMPLE_PAUSE_US(TEMP_SAMPLE_PAUSE_US))
    temperature_sensor (
        .sys_clk(sys_clk), .sys_rst_n(core_rst_n), .dq(dq),
        .temp_data(raw_temperature), .sign(negative_temperature), .sample_valid(temperature_valid),
        .sample_error(temperature_error)
    );

    BH1750_CTRL #(.CLK_HZ(CLK_HZ), .I2C_HZ(LIGHT_I2C_HZ), .CONVERSION_MS(LIGHT_CONVERSION_MS))
    light_sensor (
        .clk(sys_clk), .rst_n(core_rst_n), .rx232_tx(rx232_tx),
        .guang(light_lux), .scl(scl_bh), .sda(sda_bh), .sample_valid(light_valid),
        .sample_error(light_error)
    );

    ctrl #(.CLK_HZ(CLK_HZ), .HEAT_MAX_SECONDS(HEAT_MAX_SECONDS),
           .PUMP_MAX_SECONDS(PUMP_MAX_SECONDS), .WATER_DEBOUNCE_MS(WATER_DEBOUNCE_MS),
           .TEMP_STALE_MS(TEMP_STALE_MS), .LIGHT_STALE_MS(LIGHT_STALE_MS))
    actuator_control (
        .sys_clk(sys_clk), .sys_rst_n(core_rst_n),
        .temp(aquarium_temperature), .temp_sample_valid(temperature_valid), .temp_sample_error(temperature_error),
        .guang(light_lux), .light_sample_valid(light_valid), .light_sample_error(light_error), .water(water),
        .ctrl_led(ctrl_led), .ctrl_re(ctrl_re), .ctrl_water(ctrl_water),
        .temp_fresh(temp_fresh), .light_fresh(light_fresh)
    );

    cs13 #(.CLK_HZ(CLK_HZ)) display (
        .clk(sys_clk), .rst(core_rst_n), .temp(display_temperature), .guang(display_light),
        .temp_valid(temp_fresh), .light_valid(light_fresh),
        .key_clear(on_key), .key_on(text_key), .oled_csn(), .oled_rst(oled_res),
        .oled_dcn(oled_dc), .oled_clk(oled_clk), .oled_dat(oled_mosi)
    );
endmodule

module ctrl #(
    parameter integer CLK_HZ = 50_000_000,
    parameter integer HEAT_MAX_SECONDS = 60,
    parameter integer PUMP_MAX_SECONDS = 15,
    parameter integer WATER_DEBOUNCE_MS = 50,
    parameter integer TEMP_STALE_MS = 3000,
    parameter integer LIGHT_STALE_MS = 3000,
    parameter [15:0] HEAT_ON_TENTHS = 16'd250,
    parameter [15:0] HEAT_OFF_TENTHS = 16'd255,
    parameter [15:0] LIGHT_ON_LUX = 16'd100
) (
    input  wire        sys_clk,
    input  wire        sys_rst_n,
    input  wire [15:0] temp,
    input  wire        temp_sample_valid,
    input  wire        temp_sample_error,
    input  wire [15:0] guang,
    input  wire        light_sample_valid,
    input  wire        light_sample_error,
    input  wire        water,
    output wire        ctrl_led,
    output wire        ctrl_re,
    output wire        ctrl_water,
    output wire        temp_fresh,
    output wire        light_fresh
);
    // The clocks-per-millisecond constant is exact for the board's 50 MHz clock.
    localparam integer CYCLES_PER_MS = (CLK_HZ < 1000) ? 1 : (CLK_HZ / 1000);
    localparam integer DEBOUNCE_CYCLES = CYCLES_PER_MS * WATER_DEBOUNCE_MS;
    localparam integer TEMP_LIMIT = CYCLES_PER_MS * TEMP_STALE_MS;
    localparam integer LIGHT_LIMIT = CYCLES_PER_MS * LIGHT_STALE_MS;

    // A nested one-second divider avoids width/overflow issues with 50 MHz x 60.
    localparam integer CYCLE_WIDTH = (CLK_HZ > 1) ? $clog2(CLK_HZ) : 1;
    localparam integer HEAT_WIDTH = (HEAT_MAX_SECONDS > 1) ? $clog2(HEAT_MAX_SECONDS) : 1;
    localparam integer PUMP_WIDTH = (PUMP_MAX_SECONDS > 1) ? $clog2(PUMP_MAX_SECONDS) : 1;
    localparam integer TEMP_WIDTH = (TEMP_LIMIT > 1) ? $clog2(TEMP_LIMIT + 1) : 1;
    localparam integer LIGHT_WIDTH = (LIGHT_LIMIT > 1) ? $clog2(LIGHT_LIMIT + 1) : 1;
    localparam integer DEBOUNCE_WIDTH = (DEBOUNCE_CYCLES > 1) ? $clog2(DEBOUNCE_CYCLES) : 1;

    (* async_reg = "true" *) reg water_meta, water_sync;
    reg water_candidate, water_stable, water_known;
    reg [DEBOUNCE_WIDTH-1:0] water_debounce;
    reg [15:0] latest_temp, latest_light;
    reg [TEMP_WIDTH-1:0] temp_age;
    reg [LIGHT_WIDTH-1:0] light_age;
    reg temp_seen, light_seen;
    reg heater_on, pump_on, heater_lock, pump_lock;
    reg [CYCLE_WIDTH-1:0] heat_cycle, pump_cycle;
    reg [HEAT_WIDTH-1:0] heat_seconds;
    reg [PUMP_WIDTH-1:0] pump_seconds;

    wire settled_water = water_known && (water_debounce == DEBOUNCE_CYCLES - 1);
    wire need_water = settled_water && !water_candidate && !water_stable && !water_sync;
    wire have_water = settled_water && water_candidate && water_stable && water_sync;
    // Interlock out implausible aquarium temperature values even after good CRC.
    assign temp_fresh = temp_seen && (temp_age < TEMP_LIMIT) && (latest_temp <= 16'd500);
    assign light_fresh = light_seen && (light_age < LIGHT_LIMIT);
    assign ctrl_led = !(sys_rst_n && light_fresh && (latest_light <= LIGHT_ON_LUX));
    assign ctrl_re = !(sys_rst_n && heater_on && temp_fresh && have_water);
    assign ctrl_water = !(sys_rst_n && pump_on && need_water);

    always @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            water_meta <= 1'b1;
            water_sync <= 1'b1;
            water_candidate <= 1'b1;
            water_stable <= 1'b1;
            water_known <= 1'b0;
            water_debounce <= 0;
        end else begin
            water_meta <= water;
            water_sync <= water_meta;
            if (water_sync != water_candidate) begin
                water_candidate <= water_sync;
                water_debounce <= 0;
            end else if (water_debounce == DEBOUNCE_CYCLES - 1) begin
                water_stable <= water_candidate;
                water_known <= 1'b1;
            end else begin
                water_debounce <= water_debounce + 1'b1;
            end
        end
    end

    always @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            latest_temp <= 0;
            latest_light <= 0;
            temp_seen <= 1'b0;
            light_seen <= 1'b0;
            temp_age <= 0;
            light_age <= 0;
        end else begin
            if (temp_sample_error) begin
                temp_seen <= 1'b0;
            end else if (temp_sample_valid) begin
                latest_temp <= temp;
                temp_seen <= 1'b1;
                temp_age <= 0;
            end else if (temp_seen && temp_age < TEMP_LIMIT) begin
                temp_age <= temp_age + 1'b1;
            end

            if (light_sample_error) begin
                light_seen <= 1'b0;
            end else if (light_sample_valid) begin
                latest_light <= guang;
                light_seen <= 1'b1;
                light_age <= 0;
            end else if (light_seen && light_age < LIGHT_LIMIT) begin
                light_age <= light_age + 1'b1;
            end
        end
    end

    always @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            heater_on <= 1'b0;
            heater_lock <= 1'b0;
            heat_cycle <= 0;
            heat_seconds <= 0;
        end else begin
            if (temp_fresh && latest_temp >= HEAT_OFF_TENTHS)
                heater_lock <= 1'b0;

            if (!temp_fresh || !have_water || latest_temp >= HEAT_OFF_TENTHS) begin
                heater_on <= 1'b0;
                heat_cycle <= 0;
                heat_seconds <= 0;
            end else if (!heater_on) begin
                if (!heater_lock && latest_temp <= HEAT_ON_TENTHS)
                    heater_on <= 1'b1;
            end else if (heat_cycle == CLK_HZ - 1) begin
                heat_cycle <= 0;
                if (heat_seconds == HEAT_MAX_SECONDS - 1) begin
                    heater_on <= 1'b0;
                    heater_lock <= 1'b1;
                    heat_seconds <= 0;
                end else begin
                    heat_seconds <= heat_seconds + 1'b1;
                end
            end else begin
                heat_cycle <= heat_cycle + 1'b1;
            end
        end
    end

    always @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            pump_on <= 1'b0;
            pump_lock <= 1'b0;
            pump_cycle <= 0;
            pump_seconds <= 0;
        end else begin
            if (have_water)
                pump_lock <= 1'b0;

            if (!need_water) begin
                pump_on <= 1'b0;
                pump_cycle <= 0;
                pump_seconds <= 0;
            end else if (!pump_on) begin
                if (!pump_lock)
                    pump_on <= 1'b1;
            end else if (pump_cycle == CLK_HZ - 1) begin
                pump_cycle <= 0;
                if (pump_seconds == PUMP_MAX_SECONDS - 1) begin
                    pump_on <= 1'b0;
                    pump_lock <= 1'b1;
                    pump_seconds <= 0;
                end else begin
                    pump_seconds <= pump_seconds + 1'b1;
                end
            end else begin
                pump_cycle <= pump_cycle + 1'b1;
            end
        end
    end
endmodule

`timescale 1ns/1ps

// Reduced clock and deadlines exercise the exact RTL branches without waiting
// the board's wall-clock heat/pump limits.
module tb_controller;
    localparam CLK_HZ = 1000;
    localparam HEAT_CYCLES = CLK_HZ;
    localparam PUMP_CYCLES = CLK_HZ;
    reg clk = 0;
    reg rst_n = 1;
    reg [15:0] temp = 0;
    reg temp_valid = 0;
    reg temp_error = 0;
    reg [15:0] lux = 0;
    reg lux_valid = 0;
    reg lux_error = 0;
    reg water = 1;
    wire lamp_n, heater_n, pump_n, temp_fresh, light_fresh;
    integer checks = 0;
    integer elapsed;

    ctrl #(
        .CLK_HZ(CLK_HZ),
        .HEAT_MAX_SECONDS(1),
        .PUMP_MAX_SECONDS(1),
        .WATER_DEBOUNCE_MS(4),
        .TEMP_STALE_MS(50),
        .LIGHT_STALE_MS(16)
    ) dut (
        .sys_clk(clk),
        .sys_rst_n(rst_n),
        .temp(temp),
        .temp_sample_valid(temp_valid),
        .temp_sample_error(temp_error),
        .guang(lux),
        .light_sample_valid(lux_valid),
        .light_sample_error(lux_error),
        .water(water),
        .ctrl_led(lamp_n),
        .ctrl_re(heater_n),
        .ctrl_water(pump_n),
        .temp_fresh(temp_fresh),
        .light_fresh(light_fresh)
    );

    always #5 clk = ~clk;

    task tick(input integer cycles);
        repeat (cycles) begin
            @(posedge clk);
            #1;
        end
    endtask

    task state_is(input actual, input expected, input string label_text);
        checks = checks + 1;
        if (actual !== expected)
            $fatal(1, "%s: got %b expected %b at %t", label_text, actual, expected, $time);
    endtask

    task temperature(input [15:0] value);
        @(negedge clk);
        temp = value;
        temp_valid = 1;
        @(negedge clk);
        temp_valid = 0;
        tick(2);
    endtask

    task illumination(input [15:0] value);
        @(negedge clk);
        lux = value;
        lux_valid = 1;
        @(negedge clk);
        lux_valid = 0;
        tick(2);
    endtask

    task set_water(input value);
        @(negedge clk);
        water = value;
    endtask

    task reset_controller;
        @(negedge clk);
        rst_n = 0;
        temp_valid = 0;
        lux_valid = 0;
        temp_error = 0;
        lux_error = 0;
        #1;
        state_is(lamp_n, 1, "lamp off on reset");
        state_is(heater_n, 1, "heater off on reset");
        state_is(pump_n, 1, "pump off on reset");
        @(negedge clk);
        rst_n = 1;
        tick(11);
    endtask

    initial begin
        reset_controller();
        state_is(temp_fresh, 0, "no fresh temperature at startup");
        state_is(light_fresh, 0, "no fresh light at startup");
        state_is(heater_n, 1, "heater off before valid sample");
        state_is(lamp_n, 1, "lamp off before valid sample");
        state_is(pump_n, 1, "pump off while level normal");

        illumination(101);
        state_is(lamp_n, 1, "lamp remains off above 100 lux");
        illumination(100);
        state_is(lamp_n, 0, "lamp active at exactly 100 lux");
        tick(19);
        state_is(light_fresh, 0, "light freshness expires");
        state_is(lamp_n, 1, "lamp times out without a fresh sample");

        temperature(251);
        state_is(heater_n, 1, "heater stays off in dead band");
        temperature(250);
        state_is(heater_n, 0, "heater starts at 25.0 C");
        temperature(254);
        state_is(heater_n, 0, "heater stays active inside hysteresis");
        temperature(255);
        state_is(heater_n, 1, "heater stops at 25.5 C");
        temperature(249);
        state_is(heater_n, 0, "heater starts below setpoint");
        tick(53);
        state_is(temp_fresh, 0, "temperature freshness expires");
        state_is(heater_n, 1, "heater fails safe on a stale sample");

        temperature(249);
        set_water(0);
        tick(1);
        state_is(pump_n, 1, "pump does not start on one low clock");
        set_water(1);
        tick(12);
        state_is(pump_n, 1, "short float pulse is rejected");
        set_water(0);
        tick(12);
        state_is(pump_n, 0, "stable low float starts pump");
        state_is(heater_n, 1, "low water interlocks heater");
        set_water(1);
        tick(12);
        state_is(pump_n, 1, "normal level stops pump");
        state_is(heater_n, 0, "normal level and fresh sample allow heat");

        illumination(20);
        state_is(lamp_n, 0, "lamp active before explicit bus error");
        state_is(heater_n, 0, "heater active before explicit bus error");
        @(negedge clk);
        temp_error = 1;
        lux_error = 1;
        tick(2);
        state_is(heater_n, 1, "heater fails safe on explicit sensor error");
        state_is(lamp_n, 1, "lamp fails safe on explicit sensor error");
        state_is(temp_fresh, 0, "temperature error clears freshness");
        state_is(light_fresh, 0, "light error clears freshness");
        @(negedge clk);
        temp_error = 0;
        lux_error = 0;

        // Use an explicit pulse schedule to keep the temperature fresh while
        // counting every edge from relay activation through timeout.
        reset_controller();
        @(negedge clk);
        temp = 240;
        temp_valid = 1;
        wait (heater_n === 1'b0);
        #1;
        @(negedge clk);
        temp_valid = 0;
        elapsed = 0;
        while (heater_n === 1'b0 && elapsed <= HEAT_CYCLES) begin
            temp_valid = (elapsed % 16 == 0);
            tick(1);
            elapsed = elapsed + 1;
            @(negedge clk);
        end
        temp_valid = 0;
        if (elapsed != HEAT_CYCLES)
            $fatal(1, "Heater runtime: got %0d, expected %0d cycles", elapsed, HEAT_CYCLES);
        checks = checks + 1;
        temperature(240);
        state_is(heater_n, 1, "persistent cold does not defeat heat lockout");
        temperature(255);
        temperature(240);
        state_is(heater_n, 0, "warm threshold clears heat lockout");

        set_water(0);
        wait (pump_n === 1'b0);
        #1;
        elapsed = 0;
        while (pump_n === 1'b0 && elapsed <= PUMP_CYCLES) begin
            tick(1);
            elapsed = elapsed + 1;
        end
        if (elapsed != PUMP_CYCLES)
            $fatal(1, "Pump runtime: got %0d, expected %0d cycles", elapsed, PUMP_CYCLES);
        checks = checks + 1;
        tick(20);
        state_is(pump_n, 1, "persistent low water does not restart pump");
        set_water(1);
        tick(12);
        set_water(0);
        tick(12);
        state_is(pump_n, 0, "stable high level re-arms pump");

        $display("PASS tb_controller checks=%0d", checks);
        $finish;
    end

    initial begin
        #1000000;
        $fatal(1, "tb_controller watchdog");
    end
endmodule

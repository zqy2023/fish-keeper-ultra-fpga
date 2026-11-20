`timescale 1us/1ns

module tb_sensors;
    reg clk = 0;
    reg rst_n = 1;
    tri1 scl, sda, dq;
    wire [15:0] lux;
    wire [19:0] temperature;
    wire light_valid, temp_valid, sign, uart_tx;
    wire light_error, temp_error;
    integer light_errors = 0;
    integer temp_errors = 0;
    integer light_count = 0;
    integer temp_count = 0;
    reg previous_light_valid = 0;
    reg previous_temp_valid = 0;
    reg light_done = 0;
    reg temp_done = 0;

    BH1750_CTRL #(.CLK_HZ(1_000_000), .CONVERSION_MS(1), .I2C_HZ(100_000)) light (
        .clk(clk), .rst_n(rst_n), .scl(scl), .sda(sda),
        .rx232_tx(uart_tx), .guang(lux), .sample_valid(light_valid), .sample_error(light_error)
    );

    ds18b20 #(.CLK_HZ(1_000_000), .CONVERSION_US(1000), .SAMPLE_PAUSE_US(120)) thermometer (
        .sys_clk(clk), .sys_rst_n(rst_n), .dq(dq),
        .temp_data(temperature), .sign(sign), .sample_valid(temp_valid), .sample_error(temp_error)
    );

    bh1750_model light_slave(.scl(scl), .sda(sda));
    ds18b20_model temperature_slave(.dq(dq));

    always #0.5 clk = ~clk;
    always @(negedge clk) begin
        if (rst_n && !light_done && light_error) light_errors = light_errors + 1;
        if (rst_n && !temp_done && temp_error) temp_errors = temp_errors + 1;
        if (rst_n && light_valid) begin
            if (previous_light_valid)
                $fatal(1, "Light-valid strobes must be one master clock");
            light_count = light_count + 1;
            case (light_count)
                1: if (lux !== 100) $fatal(1, "BH1750 raw 120 expected 100 lux, observed %0d", lux);
                2: if (lux !== 200) $fatal(1, "BH1750 raw 240 expected 200 lux, observed %0d", lux);
                default: $fatal(1, "Unexpected BH1750 sample");
            endcase
        end
        if (rst_n && temp_valid) begin
            if (previous_temp_valid)
                $fatal(1, "Temperature-valid strobes must be one master clock");
            temp_count = temp_count + 1;
            case (temp_count)
                1: if ((sign !== 0) || (temperature !== 265))
                    $fatal(1, "Positive DS18B20 sample expected +26.5 C");
                2: if ((sign !== 1) || (temperature !== 55))
                    $fatal(1, "Negative DS18B20 sample expected -5.5 C");
                default: $fatal(1, "Unexpected DS18B20 sample");
            endcase
        end
        previous_light_valid = light_valid;
        previous_temp_valid = temp_valid;
    end

    initial begin
        #0.125;
        rst_n = 0;
        #10;
        rst_n = 1;
    end

    initial begin
        @(posedge rst_n);
        light_slave.hold_data_low(850);
        if (light_errors != 1) $fatal(1, "I2C stuck data must raise one error and recover");
        light_slave.reject_address();
        if (light_count != 0) $fatal(1, "I2C NACK must not emit valid data");
        light_slave.command(8'h01, 40);
        light_slave.command(8'h20, 0);
        light_slave.read_raw(16'd120);

        light_slave.command(8'h01, 0);
        light_slave.command(8'h20, 0);
        light_slave.read_raw(16'd240);
        wait (light_count == 2);
        light_done = 1;
    end

    initial begin
        @(posedge rst_n);
        temperature_slave.reset_frame(0);
        temperature_slave.transaction(16'h01a8, 0);
        wait (temp_count == 1);
        temperature_slave.transaction(16'h0120, 1);
        temperature_slave.zero_scratchpad();
        temperature_slave.transaction(16'hffa8, 0);
        wait (temp_count == 2);
        temp_done = 1;
    end

    initial begin
        wait (light_done && temp_done);
        if ((light_count != 2) || (temp_count != 2)) $fatal(1, "Unexpected sample count");
        if ((light_errors != 2) || (temp_errors != 3))
            $fatal(1, "Expected 2 light and 3 temperature fault events; observed %0d/%0d", light_errors, temp_errors);
        $display("PASS tb_sensors BH1750=2(100/200lux,stuck/NACK/retry/stretch) DS18B20=2(+26.5/-5.5C,missing/CRC/all-zero reject)");
        $finish;
    end

    initial begin
        #200000;
        $fatal(1, "tb_sensors watchdog: valid light=%0d temp=%0d", light_count, temp_count);
    end
endmodule

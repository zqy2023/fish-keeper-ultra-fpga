`timescale 1us/1ns

module tb_integration;
    reg clk = 0;
    reg rst_n = 1;
    reg water = 1;
    reg light_online = 1;
    reg temp_online = 1;
    reg [15:0] light_raw = 16'd60;
    reg [15:0] temp_raw = 16'h0180; // +24.0 C, 1/16 C per bit.
    tri1 scl, sda, dq;
    wire lamp_n, heater_n, pump_n, tx;
    wire oled_clk, oled_mosi, oled_reset, oled_dc;

    fpga_oled_clock_top #(
        .CLK_HZ(1_000_000),
        .HEAT_MAX_SECONDS(1),
        .PUMP_MAX_SECONDS(1),
        .WATER_DEBOUNCE_MS(2),
        .TEMP_STALE_MS(30),
        .LIGHT_STALE_MS(180),
        .LIGHT_CONVERSION_MS(1),
        .LIGHT_I2C_HZ(100_000),
        .TEMP_CONVERSION_US(1000),
        .TEMP_SAMPLE_PAUSE_US(120)
    ) dut (
        .sys_clk(clk), .sys_rst_n(rst_n),
        .on_key(1'b1), .text_key(1'b1), .water(water),
        .ctrl_led(lamp_n), .ctrl_re(heater_n), .ctrl_water(pump_n),
        .rx232_tx(tx), .scl_bh(scl), .sda_bh(sda), .dq(dq),
        .oled_clk(oled_clk), .oled_mosi(oled_mosi),
        .oled_res(oled_reset), .oled_dc(oled_dc)
    );

    bh1750_model light_slave(.scl(scl), .sda(sda));
    ds18b20_model temperature_slave(.dq(dq));
    always #0.5 clk = ~clk;

    initial begin
        @(posedge rst_n);
        while (light_online) begin
            light_slave.command(8'h01, 0);
            light_slave.command(8'h20, 0);
            light_slave.read_raw(light_raw);
        end
    end

    initial begin
        @(posedge rst_n);
        while (temp_online) temperature_slave.transaction(temp_raw, 0);
    end

    // Decode the actual emitted MOSI bytes, rather than checking the DUT's
    // internal scaled number. This display is wired with chip select low.
    reg spi_ready = 0;
    reg first_reset_seen = 0;
    reg [7:0] shift = 0;
    reg frame_dc;
    integer bit_count = 0;
    reg seen_off = 0;
    reg seen_on = 0;
    reg seen_24c = 0;
    reg seen_50lux = 0;
    reg seen_temp_dash = 0;
    integer page = -1;
    integer column_count = 0;
    reg [7:0] pixels [0:119];

    localparam [39:0] GLYPH_0 = 40'h3e5149453e;
    localparam [39:0] GLYPH_2 = 40'h4261514946;
    localparam [39:0] GLYPH_4 = 40'h1814127f10;
    localparam [39:0] GLYPH_5 = 40'h2745454539;
    localparam [39:0] GLYPH_DOT = 40'h0060600000;
    localparam [39:0] GLYPH_DASH = 40'h0808080808;

    function [39:0] glyph(input integer offset);
        integer base;
        begin
            base = offset * 8 + 3; // Three spacer columns per glyph.
            glyph = {pixels[base],pixels[base+1],pixels[base+2],pixels[base+3],pixels[base+4]};
        end
    endfunction

    task pixel_byte(input [7:0] value, input data_mode);
        if (!data_mode) begin
            if (value == 'hae) seen_off = 1;
            if (value == 'haf && seen_off) seen_on = 1;
            if (value >= 'hb0 && value <= 'hb7) begin
                page = value - 'hb0;
                column_count = 0;
            end
        end else if ((page == 0 || page == 2) && column_count < 120) begin
            pixels[column_count] = value;
            column_count = column_count + 1;
            if (column_count == 120) begin
                if (page == 0 && glyph(7) == GLYPH_2 && glyph(8) == GLYPH_4 &&
                    glyph(9) == GLYPH_DOT && glyph(10) == GLYPH_0)
                    seen_24c = 1;
                if (page == 2 && glyph(6) == GLYPH_0 && glyph(7) == GLYPH_0 &&
                    glyph(8) == GLYPH_0 && glyph(9) == GLYPH_5 && glyph(10) == GLYPH_0)
                    seen_50lux = 1;
                if (page == 0 && !temp_online && glyph(7) == GLYPH_DASH &&
                    glyph(8) == GLYPH_DASH && glyph(9) == GLYPH_DOT && glyph(10) == GLYPH_DASH)
                    seen_temp_dash = 1;
            end
        end
    endtask

    always @(negedge oled_reset)
        if (rst_n) first_reset_seen = 1;
    always @(posedge oled_reset)
        if (first_reset_seen) spi_ready = 1;

    always @(posedge oled_clk)
        if (spi_ready) begin
            #0.02;
            if ((oled_mosi !== 1'b0 && oled_mosi !== 1'b1) ||
                (oled_dc !== 1'b0 && oled_dc !== 1'b1))
                $fatal(1, "OLED shifted an unknown bit");
            if (bit_count == 0)
                frame_dc = oled_dc;
            else if (frame_dc !== oled_dc)
                $fatal(1, "OLED data/command changed within a byte");
            shift = {shift[6:0], oled_mosi};
            if (bit_count == 7)
                pixel_byte(shift, frame_dc);
            bit_count = (bit_count + 1) % 8;
        end

    initial begin
        #0.125;
        rst_n = 0;
        #10;
        if ({lamp_n, heater_n, pump_n} !== 3'b111)
            $fatal(1, "Unsafe startup state at restored top");
        rst_n = 1;
        #500;
        if ({lamp_n, heater_n, pump_n} !== 3'b111)
            $fatal(1, "Unvalidated sensor data reached an actuator");

        wait ({lamp_n, heater_n, pump_n} === 3'b001);
        wait (seen_on && seen_24c && seen_50lux);

        @(negedge clk); water = 0;
        #3500;
        if ({heater_n, pump_n} !== 2'b10)
            $fatal(1, "Low water must activate pump and inhibit heater");
        @(negedge clk); water = 1;
        #3500;
        if ({heater_n, pump_n} !== 2'b01)
            $fatal(1, "Resolved water level must stop pump and permit heat");

        @(negedge clk); temp_raw = 16'h01a8; // +26.5 C
        wait (heater_n === 1'b1);
        @(negedge clk); temp_raw = 16'h0180;
        wait (heater_n === 1'b0);

        @(negedge clk);
        temp_online = 0;
        light_online = 0;
        wait (({heater_n,lamp_n} === 2'b11) && seen_temp_dash);
        $display("PASS tb_integration full pin path; OLED decoded 24.0 C / 00050 lux / stale dashes; float, heater and link-loss responses");
        $finish;
    end

    initial begin
        #400000;
        $fatal(1, "tb_integration watchdog OLED on=%b 24C=%b 50lux=%b stale=%b actuators=%b%b%b",
            seen_on, seen_24c, seen_50lux, seen_temp_dash, lamp_n, heater_n, pump_n);
    end
endmodule

`timescale 1us/1ns

// Transaction-level digital slave. Edges model open-drain I2C; electrical slew,
// bus capacitance and device power are outside this test.
module bh1750_model(inout wire scl, inout wire sda);
    reg scl_low = 0;
    reg sda_low = 0;
    assign scl = scl_low ? 1'b0 : 1'bz;
    assign sda = sda_low ? 1'b0 : 1'bz;

    // Sample only settled edges. Combinational state decode can briefly
    // toggle inside a zero-time RTL delta even while an I/O line stays low.
    task scl_rise;
        begin
            @(posedge scl); #0.01;
            while (scl !== 1'b1) begin
                @(posedge scl); #0.01;
            end
        end
    endtask

    task scl_fall;
        begin
            @(negedge scl); #0.01;
            while (scl !== 1'b0) begin
                @(negedge scl); #0.01;
            end
        end
    endtask

    task wait_start;
        begin : find_start
            forever begin
                @(negedge sda); #0.01;
                if (scl === 1'b1)
                    disable find_start;
            end
        end
    endtask

    task wait_stop;
        begin : find_stop
            forever begin
                @(posedge sda); #0.01;
                if (scl === 1'b1)
                    disable find_stop;
            end
        end
    endtask

    task receive_byte(input [7:0] expected);
        reg [7:0] received;
        integer i;
        for (i = 7; i >= 0; i = i - 1) begin
            scl_rise();
            received[i] = sda;
        end
        if (received !== expected)
            $fatal(1, "BH1750 expected I2C byte %02h, observed %02h at %t", expected, received, $time);
    endtask

    task ack(input bit acknowledge, input integer stretch_us);
        scl_fall();
        sda_low = acknowledge;
        if (stretch_us > 0) begin
            scl_low = 1;
            #(stretch_us);
            scl_low = 0;
        end
        scl_rise();
        scl_fall();
        sda_low = 0;
    endtask

    task send_byte(input [7:0] value, input bit expected_master_ack);
        integer i;
        for (i = 7; i >= 0; i = i - 1) begin
            sda_low = !value[i];
            scl_rise();
            scl_fall();
        end
        sda_low = 0;
        scl_rise();
        if (sda !== !expected_master_ack)
            $fatal(1, "BH1750 wrong host ACK/NACK after byte %02h at %t", value, $time);
        scl_fall();
    endtask

    task hold_data_low(input integer duration_us);
        sda_low = 1;
        #(duration_us);
        sda_low = 0;
    endtask

    task reject_address;
        wait_start();
        receive_byte(8'h46);
        ack(0, 0);
        wait_stop();
    endtask

    task command(input [7:0] command_byte, input integer stretch_us);
        wait_start();
        receive_byte(8'h46);
        ack(1, stretch_us);
        receive_byte(command_byte);
        ack(1, 0);
        wait_stop();
    endtask

    task read_raw(input [15:0] raw_value);
        wait_start();
        receive_byte(8'h47);
        ack(1, 0);
        send_byte(raw_value[15:8], 1);
        send_byte(raw_value[7:0], 0);
        wait_stop();
    endtask
endmodule

// Dallas 1-Wire digital slave. CRC is generated independently from the full
// scratchpad with the datasheet's byte-wise reflected polynomial.
module ds18b20_model(inout wire dq);
    reg drive_low = 0;
    assign dq = drive_low ? 1'b0 : 1'bz;

    function [7:0] crc8(input [63:0] payload);
        integer octet_index, bit_index;
        reg [7:0] result, octet;
        begin
            result = 0;
            for (octet_index = 0; octet_index < 8; octet_index = octet_index + 1) begin
                octet = payload[8*octet_index +: 8];
                result = result ^ octet;
                for (bit_index = 0; bit_index < 8; bit_index = bit_index + 1)
                    result = result[0] ? ((result >> 1) ^ 8'h8c) : (result >> 1);
            end
            crc8 = result;
        end
    endfunction

    task reset_frame(input bit presence);
        realtime start;
        @(negedge dq);
        start = $realtime;
        @(posedge dq);
        if (($realtime - start) < 480 || ($realtime - start) > 960)
            $fatal(1, "1-Wire reset low duration out of range: %0.1f us", $realtime - start);
        if (presence) begin
            #25;
            drive_low = 1;
            #140;
            drive_low = 0;
        end
    endtask

    task receive_byte(input [7:0] expected);
        reg [7:0] observed;
        integer i;
        for (i = 0; i < 8; i = i + 1) begin
            @(negedge dq);
            #15;
            observed[i] = dq;
            wait (dq === 1'b1);
        end
        if (observed !== expected)
            $fatal(1, "DS18B20 expected 1-Wire command %02h, observed %02h at %t", expected, observed, $time);
    endtask

    task send_byte(input [7:0] value);
        integer i;
        for (i = 0; i < 8; i = i + 1) begin
            @(negedge dq);
            if (!value[i]) begin
                #2;
                drive_low = 1;
                #43;
                drive_low = 0;
            end else begin
                #16;
                if (dq !== 1'b1)
                    $fatal(1, "DS18B20 host failed to release read slot at %t", $time);
            end
        end
    endtask

    task zero_scratchpad;
        integer i;
        reset_frame(1);
        receive_byte(8'hcc);
        receive_byte(8'h44);
        reset_frame(1);
        receive_byte(8'hcc);
        receive_byte(8'hbe);
        for (i = 0; i < 9; i = i + 1)
            send_byte(8'h00);
    endtask

    task transaction(input [15:0] raw_temp, input bit corrupt_crc);
        reg [63:0] data;
        reg [7:0] checksum;
        integer i;
        data = {8'h10, 8'h0c, 8'hff, 8'h7f, 8'h46, 8'h4b, raw_temp};
        checksum = crc8(data);
        reset_frame(1);
        receive_byte(8'hcc);
        receive_byte(8'h44);
        reset_frame(1);
        receive_byte(8'hcc);
        receive_byte(8'hbe);
        for (i = 0; i < 8; i = i + 1)
            send_byte(data[8*i +: 8]);
        send_byte(checksum ^ (corrupt_crc ? 8'h01 : 8'h00));
    endtask
endmodule

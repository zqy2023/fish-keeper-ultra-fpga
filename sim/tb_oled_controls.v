`timescale 1ns/1ns
module tb_oled_controls;
reg clk=0;
always #10 clk=~clk;
reg rst=0, cold=0, dark=0, off_key=1, on_key=1;
wire sclk;
integer early=0;
time last_edge=0;
localparam [119:0] NO_TEMP="  TEMP:--.-    ";
localparam [119:0] NO_LUX="  LUX:-----    ";
localparam [119:0] VALID_TEMP={"  TEMP:",8'd2,8'd4,".",8'd2,"    "};
localparam [119:0] VALID_LUX={"  LUX:",8'd1,8'd2,8'd0,8'd0,8'd0,"    "};
cs13 dut(.clk(clk),.rst(rst),.temp(16'd242),.guang(16'd12000),
 .temp_valid(cold),.light_valid(dark),.key_clear(off_key),.key_on(on_key),
 .oled_csn(),.oled_rst(),.oled_dcn(),.oled_clk(sclk),.oled_dat());
always @(posedge sclk)
begin
 if (rst) begin
   if (last_edge != 0 && $time-last_edge<200) early=early+1;
   last_edge=$time;
 end
end
initial begin
 #50 rst=1;
 wait(dut.char[119:0]===NO_TEMP);
 wait(dut.char[119:0]===NO_LUX);
 repeat (30) @(negedge clk);
 cold=1; dark=1;
 wait(dut.char[119:0]===VALID_TEMP);
 wait(dut.char[119:0]===VALID_LUX);
 off_key=0;
 wait(dut.display_enabled===1'b0);
 off_key=1;
 repeat (1_010_000) @(negedge clk);
 on_key=0;
 wait(dut.display_enabled===1'b1);
 wait(dut.char[119:0]===VALID_TEMP);
 if(early!=0) $fatal(1,"SPI pulses faster than 5 MHz");
 $display("PASS tb_oled_controls OLED stale visibility, temperature 24.2 C, lux 12000, configured 5MHz maximum, active-low blank/show keys");
 $finish;
end
initial begin
 #100_000_000 $fatal(1,"timeout");
end
endmodule

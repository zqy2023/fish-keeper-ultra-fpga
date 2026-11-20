module uart_byte_tx(
   Clk,
	Rst,
	data_byte,
	send_en,
	baud_set,
	
	Rs232_Tx,
	Tx_Done,
	uart_state

  );
  
   input Clk;
	input Rst;
	input [15:0]data_byte;
	input send_en;
	input [2:0]baud_set;
	
	output reg Rs232_Tx;
	output reg Tx_Done;
	output reg uart_state;
	
	reg [15:0]div_cnt;//分频计数器
	reg bps_clk;//波特率时钟
	reg [15:0]bps_DR;//分频计数最大值
	reg [4:0]bps_cnt;//波特率时钟计数器
	
	
	reg [15:0]r_data_byte;
	
	localparam start_bit = 1'b0;
	localparam stop_bit = 1'b1;

	
	always@(posedge Clk or negedge Rst)
	if(!Rst)
	   uart_state <= 1'b0;
	else if(send_en )
	   uart_state <= 1'b1;
	else if(Tx_Done)
	   uart_state <= 1'b0;
	else
	   uart_state <= uart_state;
	
	
	always@(posedge Clk or negedge Rst)
	if(!Rst)
	   r_data_byte <= 8'd0;
	else if(send_en)
	   r_data_byte <= data_byte;
	else
	   r_data_byte <= r_data_byte;
		
	
	always@(posedge Clk or negedge Rst)
	if(!Rst)
	   bps_DR <= 16'd5207;
	else begin
	   case(baud_set)
		  0:bps_DR <= 16'd5207;
		  1:bps_DR <= 16'D2603;
		  2:bps_DR <= 16'd1301;
		  3:bps_DR <= 16'd867;
		  4:bps_DR <= 16'd433;
		  default:bps_DR <= 16'd5207;
		endcase
	 end
		  
	
	
//counter
	always@(posedge Clk or negedge Rst)
	if(!Rst)
	   div_cnt <= 16'd0;
	else if(uart_state)begin
	     if(div_cnt == bps_DR)
		     div_cnt <= 16'd0;
		  else
		     div_cnt <=div_cnt + 1'b1;
		  end
	else
		div_cnt <= 16'd0;
	
//bps_clk	
	always@(posedge Clk or negedge Rst)
	if(!Rst)
	   bps_clk <= 1'b0;
	else if(div_cnt == 1'b1)
	   bps_clk <=1'b1;
	else
	   bps_clk <= 1'b0;
		
	 
   always@(posedge Clk or negedge Rst)
	if(!Rst)
      bps_cnt <= 5'd0;
	else if(Tx_Done)
      bps_cnt <= 5'd0;
	else if(bps_clk)
      bps_cnt <= bps_cnt + 1'b1;
	else
      bps_cnt <= bps_cnt;
		

   always@(posedge Clk or negedge Rst)
	if(!Rst)
	   Tx_Done <= 1'b0;
	else if(bps_cnt == 5'd21)
	   Tx_Done <= 1'b1;
	else
	   Tx_Done <= 1'b0;
		
		
	always@(posedge Clk or negedge Rst)
	if(!Rst)
	   Rs232_Tx <= 1'b1;
	else begin
	   case(bps_cnt)
		   0:Rs232_Tx <= 1'b1;
			1:Rs232_Tx <= start_bit;
			2:Rs232_Tx <= r_data_byte[8];
			3:Rs232_Tx <= r_data_byte[9];
			4:Rs232_Tx <= r_data_byte[10];
			5:Rs232_Tx <= r_data_byte[11];
			6:Rs232_Tx <= r_data_byte[12];
			7:Rs232_Tx <= r_data_byte[13];
			8:Rs232_Tx <= r_data_byte[14];
			9:Rs232_Tx <= r_data_byte[15];
			10:Rs232_Tx <= stop_bit;
			11:Rs232_Tx <= 1'b1;
			12:Rs232_Tx <= start_bit;
			13:Rs232_Tx <= r_data_byte[0];
			14:Rs232_Tx <= r_data_byte[1];
			15:Rs232_Tx <= r_data_byte[2];
			16:Rs232_Tx <= r_data_byte[3];
			17:Rs232_Tx <= r_data_byte[4];
			18:Rs232_Tx <= r_data_byte[5];
			19:Rs232_Tx <= r_data_byte[6];
			20:Rs232_Tx <= r_data_byte[7];
			21:Rs232_Tx <= stop_bit;
			default:Rs232_Tx <= 1'b1;
		endcase
	 end
endmodule 

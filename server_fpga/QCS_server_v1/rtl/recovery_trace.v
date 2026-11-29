// Passive transition recorder. Outputs go ONLY to JTAG. No RX control output.
// 4096 x 128-bit records, four block-RAM banks; read four records per VIO access.
module recovery_trace (
 input wire clk, arm, enable_stop, disable_stop,
 input wire [31:0] diag,
 input wire [63:0] causes,
 input wire tx_first, rx_first,
 input wire [63:0] control,
 output wire [255:0] status,
 output wire [511:0] read_data
);
 (* ram_style="block" *) reg [127:0] bank0[0:1023];
 (* ram_style="block" *) reg [127:0] bank1[0:1023];
 (* ram_style="block" *) reg [127:0] bank2[0:1023];
 (* ram_style="block" *) reg [127:0] bank3[0:1023];
 reg [127:0] rd0=0,rd1=0,rd2=0,rd3=0;
 reg [12:0] count=0;
 reg running=0, frozen=0, full=0, enabled=0, disabled=0;
 reg seen_tx=0,seen_rx=0;
 reg [31:0] tick=0, enable_tick=32'hFFFFFFFF, disable_tick=32'hFFFFFFFF;
 reg [31:0] end_tick=32'hFFFFFFFF, window_ticks=40000000;
 reg [31:0] old_diag=0;
 reg [63:0] old_causes=0;
 wire close_window = enabled && tick-enable_tick >= window_ticks;
 wire finish=control[16] || close_window;
 wire first_tx=tx_first && !seen_tx;
 wire first_rx=rx_first && !seen_rx;
 // Exclude high-rate AXI activity, live watchdog counts and CC-detect pulses.
 // They are still sampled in each record, but do not independently trigger it.
 wire changed=(((diag^old_diag)&32'hFFFF07FF)!=0) ||
              (((causes^old_causes)&64'h0F0000000BFFFFFF)!=0);
 wire capture=arm || (running && (changed || enable_stop || disable_stop || first_tx || first_rx || finish));
 wire [63:0] markers={enable_stop,disable_stop,arm,1'b0,28'd0,first_rx,first_tx,finish,29'd0};
 wire [31:0] record_tick=arm ? 32'd0 : tick;
 wire [127:0] entry={record_tick,(causes|markers),diag};
 always @(posedge clk) begin
  rd0<=bank0[control[9:0]]; rd1<=bank1[control[9:0]];
  rd2<=bank2[control[9:0]]; rd3<=bank3[control[9:0]];
  old_diag<=diag; old_causes<=causes;
  if (capture && (arm || count<4096)) begin
   case (arm ? 2'd0 : count[1:0])
    0:bank0[arm ? 10'd0 : count[11:2]]<=entry;
    1:bank1[count[11:2]]<=entry;
    2:bank2[count[11:2]]<=entry;
    3:bank3[count[11:2]]<=entry;
   endcase
  end
  if (arm) begin
   count<=1;running<=1;frozen<=0;full<=0;enabled<=0;disabled<=0;
   tick<=1;enable_tick<=32'hFFFFFFFF;disable_tick<=32'hFFFFFFFF;end_tick<=32'hFFFFFFFF;
   window_ticks<=control[63:32];seen_tx<=tx_first;seen_rx<=rx_first;
  end else if (running) begin
   if(tick!=32'hFFFFFFFE) tick<=tick+1'b1;
   if(enable_stop && !enabled) begin enable_tick<=tick;enabled<=1;end
   if(disable_stop && !disabled) begin disable_tick<=tick;disabled<=1;end
   if(first_tx)seen_tx<=1;
   if(first_rx)seen_rx<=1;
   if(capture && count<4096) begin
    count<=count+1'b1;
    if(count==4095)begin running<=0;frozen<=1;full<=1;end_tick<=tick;end
   end
   if(finish)begin running<=0;frozen<=1;end_tick<=tick;end
  end
 end
 assign read_data={rd3,rd2,rd1,rd0};
 assign status={window_ticks,26'd0,disabled,enabled,full,frozen,running,1'b0,
                tick,end_tick,disable_tick,enable_tick,19'd0,count,32'h54524331};
endmodule

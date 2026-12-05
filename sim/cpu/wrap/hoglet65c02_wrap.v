// hoglet67/verilog-6502 cpu_65c02 (Arlet Ottens + 65C02 extensions by David Banks and Ed Spittles).
// The core expects synchronous memory: DI = data of the address presented in the previous cycle.
// Modelled by registering the bench's read data at the rising edge.
// The core's SYNC output is registered and high in the DECODE cycle, i.e. one cycle AFTER the opcode
// address was on AB.  The bench needs SYNC in the opcode-fetch cycle itself, so the wrapper computes the
// D input of that flop (the same case statement, state codes copied from cpu_65c02.v).
module dut_wrap(input clk, input res_n, input irq_n, input nmi_n, input rdy,
                output [15:0] addr, output we, output [7:0] wdata, input [7:0] rdata,
                output sync, output noread);
  reg [7:0] di_q = 8'h00;
  always @(posedge clk) di_q <= rdata;
  wire sync_late;
  cpu_65c02 cpu(.clk(clk), .reset(~res_n), .AB(addr), .DI(di_q), .DO(wdata), .WE(we),
                .IRQ(~irq_n), .NMI(~nmi_n), .RDY(rdy), .SYNC(sync_late));
  reg s;
  always @* begin
    case (cpu.state)
      6'd5:  s = !cpu.cond_true;                 // BRA0
      6'd6:  s = !(cpu.CO ^ cpu.backwards);      // BRA1
      6'd7, 6'd13, 6'd36, 6'd34, 6'd32, 6'd41, 6'd23: s = 1'b1;  // BRA2 FETCH REG PUSH1 PULL2 RTI4 JMP1
      default: s = 1'b0;
    endcase
  end
  assign sync = s & res_n;
  assign noread = 1'b0;
endmodule

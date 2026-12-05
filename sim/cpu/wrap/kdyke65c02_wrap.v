// kdyke/65xx cpu6502 built with CMOS=1 (65C02).  'address', 'write' and data_o are the registered bus of the
// current cycle; data_i must be the data at 'address' during the same cycle.
module dut_wrap(input clk, input res_n, input irq_n, input nmi_n, input rdy,
                output [15:0] addr, output we, output [7:0] wdata, input [7:0] rdata,
                output sync, output noread);
  wire w;
  cpu6502 cpu(.clk(clk), .reset(~res_n), .nmi(~nmi_n), .irq(~irq_n), .ready(rdy), .write(w), .write_next(),
              .sync(sync), .address(addr), .address_next(), .data_i(rdata), .data_o(wdata), .data_o_next(),
              .cpu_state(), .t(), .cpu_int());
  assign we = w;
  assign noread = 1'b0;
endmodule

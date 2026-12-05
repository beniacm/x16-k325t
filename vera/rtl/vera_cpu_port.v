//`default_nettype none
// vera_cpu_port.v (x16-k325t, new): the CPU side of VERA's bus, in the CPU clock domain.
//
// Replaces the asynchronous capture registers of upstream top.v (clocked by the bus strobes)
// with registers in the CPU's clock, keeping their timing:
//   CPU cycle = two clk periods: first half (phi2 = 0), second half (phi2 = 1, PHI2 high).
//   The CPU presents cs / we / a / d at the start of the cycle and holds them for the cycle.
//   Edge into PHI2 high : strobe level on (rd or wr), read / write ADDRESS captured
//                          (upstream: posedge of the strobe)
//   Edge at cycle end   : strobe off, WRITE DATA captured (upstream: negedge of the strobe);
//                          the CPU latches the read data at the same edge (rddata_q).
// VERA synchronises the strobe levels into clk25 with its own 3-flip-flop chain and acts on
// their falling edge, exactly as upstream.  Address / data are held until the next strobe of
// the same kind, i.e. stable whenever VERA samples them.
// For an 8 MHz 65C02, clk = 16 MHz and phi2 toggles every clk (the CPU advances when phi2 = 1).

module vera_cpu_port(
    input  wire       clk,         // CPU-side clock (2 x the CPU cycle rate)
    input  wire       phi2,        // 0 = first half of the CPU cycle, 1 = second half
    input  wire       cs,          // this CPU cycle accesses VERA ($9F20-$9F3F)
    input  wire       we,          // write cycle
    input  wire [4:0] a,
    input  wire [7:0] d,
    output reg  [7:0] rddata_q,    // read data latched at the end of the cycle

    // to vera_top
    output reg        bus_read   = 1'b0,
    output reg        bus_write  = 1'b0,
    output wire [4:0] bus_a,
    output reg  [4:0] bus_rdaddr = 5'd0,
    output reg  [4:0] bus_wraddr = 5'd0,
    output reg  [7:0] bus_wrdata = 8'd0,
    input  wire [7:0] bus_rddata);

    assign bus_a = a;

    // bus_rddata comes from VERA's clk25 registers: an asynchronous sample, as on the real
    // machine (the CPU latches the data bus at the end of PHI2).  One flip-flop: the CPU core
    // only uses it a full clk later.
    (* ASYNC_REG = "TRUE" *) reg [7:0] rd_sample = 8'd0;

    always @(posedge clk) begin
        if (!phi2) begin
            // edge into PHI2 high
            bus_read  <= cs && !we;
            bus_write <= cs &&  we;
            if (cs && !we) bus_rdaddr <= a;
            if (cs &&  we) bus_wraddr <= a;
        end else begin
            // end of the CPU cycle
            if (bus_write) bus_wrdata <= d;
            if (bus_read)  rd_sample  <= bus_rddata;
            bus_read  <= 1'b0;
            bus_write <= 1'b0;
        end
    end

    always @* rddata_q = rd_sample;

endmodule

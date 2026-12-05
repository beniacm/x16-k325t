//`default_nettype none
// Port (x16-k325t): the four iCE40 SP256K single-port RAMs (2 x 16K x 32 bit, nibble write
// mask) are replaced by eight inferred 32K x 4 bit lanes, one per write nibble.  Each lane is
// a plain synchronous single-port RAM with registered read and its own write enable, which
// Vivado maps to 4 RAMB36 (8 lanes = 32 RAMB36 = 128 KB).  bus_addr[14] selected between the
// two SPRAM pairs; here it is simply the top address bit.  Read data has the SPRAM latency
// (one clock).  Read during write returns the old word (read-first); upstream's SPRAM output
// during a write cycle is undefined (see doc/vera_port.md "read during write").

module main_ram(
    input  wire        clk,

    // Slave bus interface
    input  wire [14:0] bus_addr,
    input  wire [31:0] bus_wrdata,
    input  wire  [7:0] bus_wrnibblesel,
    output wire [31:0] bus_rddata,
    input  wire        bus_write);

    genvar n;
    generate
        for (n = 0; n < 8; n = n + 1) begin : lane
            (* ram_style = "block" *) reg [3:0] mem [0:32767];
            reg [3:0] q;

            always @(posedge clk) begin
                if (bus_write && bus_wrnibblesel[n])
                    mem[bus_addr] <= bus_wrdata[4*n +: 4];
                q <= mem[bus_addr];
            end

            assign bus_rddata[4*n +: 4] = q;
        end
    endgenerate

endmodule

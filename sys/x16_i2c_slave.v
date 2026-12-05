// x16_i2c_slave.v - I2C slave bit engine (x16-k325t, milestone 2).  No clock stretching (the KERNAL
// bit-bangs SCL with the VIA and waits for SCL high, so a non-stretching slave is fine).
// scl / sda are the bus levels, synchronous to clk (the VIA drives them from clk registers; a board
// version with external pins would add a 2-flip-flop synchroniser in front).
// Byte interface: wr_stb with wr_byte / wr_index (0 = first byte after the address) for each received
// byte; rd_req one clock before a byte is sent, the device answers with rd_byte in the same clock
// (combinationally) and may update its state on rd_req.
`default_nettype none

module x16_i2c_slave #(parameter [6:0] ADDR = 7'h42) (
    input  wire       clk,
    input  wire       rst,
    input  wire       scl,
    input  wire       sda,
    output reg        sda_low = 1'b0,
    output reg        wr_stb = 1'b0,
    output reg  [7:0] wr_byte = 8'd0,
    output reg  [3:0] wr_index = 4'd0,
    output reg        rd_req = 1'b0,
    input  wire [7:0] rd_byte,
    output reg        busy = 1'b0          // between our START+address and STOP
);
    localparam IDLE = 3'd0, ADDR_B = 3'd1, ADDR_ACK = 3'd2, WR_B = 3'd3, WR_ACK = 3'd4,
               RD_B = 3'd5, RD_ACK = 3'd6;
    reg [2:0] st = IDLE;
    reg       scl_d = 1'b1, sda_d = 1'b1;
    reg [3:0] bitn = 4'd0;
    reg [7:0] sh = 8'd0;
    reg       rnw = 1'b0;
    reg       rd_load = 1'b0;
    wire scl_rise = scl && !scl_d;
    wire scl_fall = !scl && scl_d;
    wire start    = scl && scl_d && sda_d && !sda;
    wire stop     = scl && scl_d && !sda_d && sda;

    always @(posedge clk) begin
        scl_d <= scl; sda_d <= sda;
        wr_stb <= 1'b0; rd_req <= 1'b0;
        if (rd_load) begin                       // device answered rd_req: drive the MSB
            sh <= {rd_byte[6:0], 1'b0};
            sda_low <= !rd_byte[7];
            rd_load <= 1'b0;
        end
        if (rst || stop) begin
            st <= IDLE; sda_low <= 1'b0; busy <= 1'b0; rd_load <= 1'b0;
        end else if (start) begin
            st <= ADDR_B; bitn <= 4'd0; sda_low <= 1'b0; busy <= 1'b0; rd_load <= 1'b0;
        end else case (st)
            ADDR_B, WR_B: begin
                if (scl_rise) begin sh <= {sh[6:0], sda}; bitn <= bitn + 4'd1; end
                if (scl_fall && bitn == 4'd8) begin
                    if (st == ADDR_B) begin
                        if (sh[7:1] == ADDR) begin
                            rnw <= sh[0]; sda_low <= 1'b1; st <= ADDR_ACK; busy <= 1'b1;
                            wr_index <= 4'd0;
                        end else st <= IDLE;
                    end else begin
                        wr_stb <= 1'b1; wr_byte <= sh; sda_low <= 1'b1; st <= WR_ACK;
                    end
                end
            end
            ADDR_ACK, WR_ACK: if (scl_fall) begin
                sda_low <= 1'b0; bitn <= 4'd0;
                if (st == WR_ACK && wr_index != 4'd15) wr_index <= wr_index + 4'd1;
                if (rnw) begin st <= RD_B; rd_req <= 1'b1; rd_load <= 1'b1; end
                else st <= WR_B;
            end
            RD_B: if (scl_fall && !rd_load) begin
                bitn <= bitn + 4'd1;
                if (bitn == 4'd7) begin sda_low <= 1'b0; st <= RD_ACK; end   // release for the master's ACK
                else begin sda_low <= !sh[7]; sh <= {sh[6:0], 1'b0}; end
            end
            RD_ACK: begin
                if (scl_rise) rnw <= !sda;                                    // ACK (low) -> keep reading
                if (scl_fall) begin
                    bitn <= 4'd0;
                    if (rnw) begin st <= RD_B; rd_req <= 1'b1; rd_load <= 1'b1; end
                    else st <= IDLE;                                          // NACK: wait for STOP
                end
            end
            default: ;
        endcase
    end
endmodule

`default_nettype wire

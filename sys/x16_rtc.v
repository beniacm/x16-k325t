// x16_rtc.v - Microchip MCP7940N real-time clock model on I2C address $6F (x16-k325t, milestone 2).
// Registers (MCP7940N data sheet): $00 seconds (bit 7 ST = oscillator start), $01 minutes, $02 hours
// (24 h kept; bit 6 = 12 h mode is stored but the count stays 24 h), $03 weekday (bit 5 OSCRUN read
// only, bit 3 VBATEN), $04 date, $05 month (bit 5 LPYR read only), $06 year, $07-$1F control /
// alarms / time stamps stored and read back, $20-$5F 64 bytes of SRAM, $60-$FF read $FF.
// The register pointer auto-increments on reads and writes (the real chip; the official emulator does
// not increment on reads, which makes no difference to single-register transactions).
// Power-up as the emulator without -rtc: oscillator stopped, 00:00:00, weekday 1, 01.01.00, VBATEN 1.
// Time counts with a 1 Hz tick from clk (TICKS_PER_S).  Parallel side: 'set' loads a BCD time and
// starts the oscillator; the SRAM can be read by the bridge (nv_addr / nv_q) and 'nv_dirty' tells it
// that the KERNAL changed it (set by every I2C write into $20-$5F, cleared by nv_clear_dirty; a write in the
// same clock as the clear wins).  nv_we / nv_waddr / nv_wdata preload the SRAM (the bridge at core start,
// while the CPU is held); a preload does not set nv_dirty.  One write port: an I2C write in the same clock
// as a preload write is the one that happens (the bridge preloads only while the CPU is in reset).
`default_nettype none

module x16_rtc #(parameter integer TICKS_PER_S = 16000000) (
    input  wire        clk,
    input  wire        rst,
    input  wire        scl,
    input  wire        sda,
    output wire        sda_low,
    input  wire        set,
    input  wire [55:0] set_time,        // {year, month, date, wkday, hours, minutes, seconds} (BCD)
    input  wire  [5:0] nv_addr,
    output wire  [7:0] nv_q,
    output reg         nv_dirty = 1'b0,
    input  wire        nv_clear_dirty,
    input  wire        nv_we,
    input  wire  [5:0] nv_waddr,
    input  wire  [7:0] nv_wdata
);
    wire       wr_stb, rd_req;
    wire [7:0] wr_byte;
    wire [3:0] wr_index;
    reg  [7:0] rd_byte;
    x16_i2c_slave #(.ADDR(7'h6F)) i2c(.clk(clk), .rst(rst), .scl(scl), .sda(sda), .sda_low(sda_low),
        .wr_stb(wr_stb), .wr_byte(wr_byte), .wr_index(wr_index), .rd_req(rd_req), .rd_byte(rd_byte), .busy());

    reg [7:0] ptr = 8'd0;
    reg [6:0] sec = 7'h00, min = 7'h00;
    reg [5:0] hour = 6'h00;
    reg       h12 = 1'b0;
    reg [2:0] wkday = 3'd1;
    reg       vbaten = 1'b1;
    reg [5:0] date = 6'h01;
    reg [4:0] month = 5'h01;
    reg [7:0] year = 8'h00;
    reg       st = 1'b0;
    reg [7:0] ctl [7:31];
    reg [7:0] sram [0:63];
    integer i;
    initial begin
        for (i = 7; i < 32; i = i + 1) ctl[i] = 8'h00;
        for (i = 0; i < 64; i = i + 1) sram[i] = 8'h00;
    end
    assign nv_q = sram[nv_addr];

    // BCD helpers
    function [7:0] bcd_inc(input [7:0] v);
        bcd_inc = (v[3:0] == 4'd9) ? {v[7:4] + 4'd1, 4'd0} : {v[7:4], v[3:0] + 4'd1};
    endfunction
    wire [7:0] yb = year;
    // leap year for 2000-2099: binary year % 4 == 0  <=>  BCD: (tens even and ones in {0,4,8}) or (tens odd and ones in {2,6})
    wire leap = (!yb[4] && (yb[3:0] == 4'd0 || yb[3:0] == 4'd4 || yb[3:0] == 4'd8)) ||
                ( yb[4] && (yb[3:0] == 4'd2 || yb[3:0] == 4'd6));
    reg [5:0] dim;   // days in month, BCD
    always @* case (month)
        5'h02: dim = leap ? 6'h29 : 6'h28;
        5'h04, 5'h06, 5'h09, 5'h11: dim = 6'h30;
        default: dim = 6'h31;
    endcase

    always @* begin
        case (ptr)
            8'h00: rd_byte = {st, sec};
            8'h01: rd_byte = {1'b0, min};
            8'h02: rd_byte = {1'b0, h12, hour};
            8'h03: rd_byte = {2'b00, st, 1'b0, vbaten, wkday};
            8'h04: rd_byte = {2'b00, date};
            8'h05: rd_byte = {2'b00, leap, month};
            8'h06: rd_byte = year;
            default: rd_byte = (ptr < 8'h20) ? ctl[ptr[4:0]] : (ptr < 8'h60) ? sram[ptr[5:0] - 6'd32] : 8'hFF;
        endcase
    end

    // SRAM write port: I2C data write into $20-$5F, else the preload port
    wire       i2c_data_wr = wr_stb && (wr_index != 4'd0) && !set;
    wire       i2c_sram_we = i2c_data_wr && (ptr >= 8'h20) && (ptr < 8'h60);
    wire       sram_we    = i2c_sram_we || nv_we;
    wire [5:0] sram_wa    = i2c_sram_we ? (ptr[5:0] - 6'd32) : nv_waddr;
    wire [7:0] sram_wd    = i2c_sram_we ? wr_byte : nv_wdata;
    always @(posedge clk) if (sram_we) sram[sram_wa] <= sram_wd;

    reg [24:0] tick = 25'd0;
    always @(posedge clk) begin
        if (nv_clear_dirty) nv_dirty <= 1'b0;
        if (i2c_sram_we) nv_dirty <= 1'b1;
        if (set) begin
            {year, month, date, wkday, hour, min, sec} <=
                {set_time[55:48], set_time[44:40], set_time[37:32], set_time[26:24], set_time[21:16], set_time[14:8], set_time[6:0]};
            st <= 1'b1; tick <= 25'd0;
        end else if (wr_stb) begin
            if (wr_index == 4'd0) ptr <= wr_byte;
            else begin
                ptr <= ptr + 8'd1;
                case (ptr)
                    8'h00: begin st <= wr_byte[7]; sec <= wr_byte[6:0]; end
                    8'h01: min <= wr_byte[6:0];
                    8'h02: begin h12 <= wr_byte[6]; hour <= wr_byte[5:0]; end
                    8'h03: begin vbaten <= wr_byte[3]; wkday <= wr_byte[2:0]; end
                    8'h04: date <= wr_byte[5:0];
                    8'h05: month <= wr_byte[4:0];
                    8'h06: year <= wr_byte;
                    default: if (ptr < 8'h20) ctl[ptr[4:0]] <= wr_byte;
                             // $20-$5F: the SRAM write port above
                endcase
            end
        end else if (rd_req) begin
            ptr <= ptr + 8'd1;
        end else if (st) begin
            if (tick == TICKS_PER_S - 1) begin
                tick <= 25'd0;
                if (sec != 7'h59) sec <= bcd_inc({1'b0, sec});
                else begin
                    sec <= 7'h00;
                    if (min != 7'h59) min <= bcd_inc({1'b0, min});
                    else begin
                        min <= 7'h00;
                        if (hour != 6'h23) hour <= bcd_inc({2'b0, hour});
                        else begin
                            hour <= 6'h00;
                            wkday <= (wkday == 3'd7) ? 3'd1 : wkday + 3'd1;
                            if (date != dim) date <= bcd_inc({2'b0, date});
                            else begin
                                date <= 6'h01;
                                if (month != 5'h12) month <= bcd_inc({3'b0, month});
                                else begin month <= 5'h01; year <= (year == 8'h99) ? 8'h00 : bcd_inc(year); end
                            end
                        end
                    end
                end
            end else tick <= tick + 25'd1;
        end
    end
endmodule

`default_nettype wire

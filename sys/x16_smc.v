// x16_smc.v - System Management Controller register model on I2C address $42 (x16-k325t, milestone 2).
// Behaviour follows the official emulator's SMC (x16-emulator src/smc.c, BSD-2, M. Steil), which is the
// reference the ROM R49 is tested against, and the SMC register list of x16-smc's README:
//   write $01 $00 power off, $01 $01 hard reboot, $02 $00 reset, $03 $00 NMI, $05 activity LED,
//         $20 mouse device id, $40 default read offset
//   read  $07 / $41 key code (0 = none), $43 key code then mouse, $42 / $21 mouse packet,
//         $22 mouse id, $09 power-on by long press, $30-$32 version, others $FF
// A write transaction: first byte = offset, second byte = data (executed); like the emulator, the
// offset then returns to the default read offset.  Every byte read uses the current offset and then
// returns it to the default read offset ($41 after power-up).
// Parallel side for the Linux bridge / bench: key codes (IBM key numbers, bit 7 = release) and mouse
// bytes into 16-entry queues (a full queue drops, as the emulator's ring buffer).
`default_nettype none

module x16_smc #(parameter [7:0] VER0 = 8'd47, VER1 = 8'd0, VER2 = 8'd0) (
    input  wire       clk,
    input  wire       rst,            // power-up only: queues, offsets, mouse id (the SMC is its own MCU and
                                      // keeps running through the machine reset it drives)
    input  wire       bus_rst,        // machine reset: the I2C bit engine returns to idle and releases SDA
    input  wire       scl,
    input  wire       sda,
    output wire       sda_low,
    input  wire       kbd_valid,
    input  wire [7:0] kbd_code,
    output wire       kbd_full,
    input  wire       mse_valid,
    input  wire [7:0] mse_byte,
    input  wire       pwr_long_press,
    output reg        poweroff = 1'b0,
    output reg        reset_req = 1'b0,
    output reg        nmi = 1'b0,
    output reg        nmi_evt = 1'b0,   // one clk pulse per NMI request ($03 $00)
    output reg  [7:0] led = 8'd0
);
    wire       wr_stb, rd_req;
    wire [7:0] wr_byte;
    wire [3:0] wr_index;
    reg  [7:0] rd_byte;
    x16_i2c_slave #(.ADDR(7'h42)) i2c(.clk(clk), .rst(rst || bus_rst), .scl(scl), .sda(sda), .sda_low(sda_low),
        .wr_stb(wr_stb), .wr_byte(wr_byte), .wr_index(wr_index), .rd_req(rd_req), .rd_byte(rd_byte), .busy());

    // queues
    reg [7:0] kq [0:15];
    reg [3:0] kh = 4'd0, kt = 4'd0;
    reg [7:0] mq [0:15];
    reg [3:0] mh = 4'd0, mt = 4'd0;
    wire [3:0] mcount = mh - mt;
    assign kbd_full = (kh + 4'd1) == kt;

    reg [7:0] offset = 8'h41, default_op = 8'h41, mouse_id = 8'd0;
    reg       dflt_state = 1'b0;
    reg [2:0] mse_count = 3'd0;
    reg       pos = 1'b0;          // 0: next written byte is the offset, 1: data
    reg       long_press = 1'b0;
    reg [7:0] nmi_cnt = 8'd0;

    wire [2:0] msize = (mouse_id == 8'd3 || mouse_id == 8'd4) ? 3'd4 : 3'd3;
    wire       kbd_empty = kh == kt;
    wire [7:0] kbd_head = kbd_empty ? 8'h00 : kq[kt];

    // what a read at the current offset returns, and which queue it pops
    reg       pop_k, pop_m, set_ds, clr_ds, clr_lp;
    reg [2:0] mc_next;
    always @* begin
        rd_byte = 8'hFF; pop_k = 1'b0; pop_m = 1'b0; set_ds = 1'b0; clr_ds = 1'b0; clr_lp = 1'b0;
        mc_next = mse_count;
        case (offset)
            8'h43, 8'h42, 8'h21: begin
                if (offset == 8'h43 && !dflt_state) begin
                    set_ds = 1'b1; rd_byte = kbd_head; pop_k = !kbd_empty;
                end else if (mse_count == 3'd0 && {1'b0, mcount} >= {2'b0, msize}) begin
                    mc_next = 3'd1; rd_byte = mq[mt]; pop_m = 1'b1;
                end else if (mse_count != 3'd0) begin
                    rd_byte = mq[mt]; pop_m = 1'b1;
                    if (mse_count + 3'd1 == msize) begin mc_next = 3'd0; clr_ds = 1'b1; end
                    else mc_next = mse_count + 3'd1;
                end else begin
                    mc_next = 3'd0; clr_ds = 1'b1; rd_byte = 8'h00;
                end
            end
            8'h41, 8'h07: begin
                if (offset == 8'h41) clr_ds = 1'b1;
                rd_byte = kbd_head; pop_k = !kbd_empty;
            end
            8'h09: begin rd_byte = {7'd0, long_press}; clr_lp = 1'b1; end
            8'h22: rd_byte = mouse_id;
            8'h30: rd_byte = VER0;
            8'h31: rd_byte = VER1;
            8'h32: rd_byte = VER2;
            default: rd_byte = 8'hFF;
        endcase
    end

    always @(posedge clk) begin
        poweroff <= 1'b0; reset_req <= 1'b0; nmi_evt <= 1'b0;
        if (nmi_cnt != 0) nmi_cnt <= nmi_cnt - 8'd1;
        nmi <= nmi_cnt != 0;
        if (pwr_long_press) long_press <= 1'b1;
        if (kbd_valid && !kbd_full) begin kq[kh] <= kbd_code; kh <= kh + 4'd1; end
        if (mse_valid && (mh + 4'd1) != mt) begin mq[mh] <= mse_byte; mh <= mh + 4'd1; end
        if (bus_rst && !rst) begin               // machine reset: an unfinished transaction is dropped
            pos <= 1'b0; offset <= default_op;
        end else if (rst) begin
            kh <= 4'd0; kt <= 4'd0; mh <= 4'd0; mt <= 4'd0; offset <= 8'h41; default_op <= 8'h41;
            dflt_state <= 1'b0; mse_count <= 3'd0; pos <= 1'b0; mouse_id <= 8'd0;
        end else if (rd_req) begin
            if (pop_k) kt <= kt + 4'd1;
            if (pop_m) mt <= mt + 4'd1;
            if (set_ds) dflt_state <= 1'b1;
            if (clr_ds) dflt_state <= 1'b0;
            if (clr_lp) long_press <= 1'b0;
            mse_count <= mc_next;
            offset <= default_op;
            pos <= 1'b0;
        end else if (wr_stb) begin
            if (!pos) begin
                offset <= wr_byte; pos <= 1'b1;
            end else begin
                pos <= 1'b0;
                offset <= (offset == 8'h40) ? wr_byte : default_op;
                case (offset)
                    8'h01: if (wr_byte == 8'h00) poweroff <= 1'b1; else if (wr_byte == 8'h01) reset_req <= 1'b1;
                    8'h02: if (wr_byte == 8'h00) reset_req <= 1'b1;
                    8'h03: if (wr_byte == 8'h00) begin nmi_cnt <= 8'd32; nmi_evt <= 1'b1; end
                    8'h05: led <= wr_byte[7] ? 8'hFF : 8'h00;
                    8'h20: mouse_id <= wr_byte;
                    8'h40: begin default_op <= wr_byte; dflt_state <= 1'b0; end
                    default: ;
                endcase
            end
        end
    end
endmodule

`default_nettype wire

//`default_nettype none
// linux_fb_x16.v (x16-k325t board top 3) -- the Linux module's own picture as a second HDMI source.
// A Verilog port of the MEGA65 K325T port's linux_fb.vhdl (https://github.com/beniacm/mega65-core-k325t-cm4 src/vhdl, BT.656
// variant for the Radxa CM3; same buffer, same write side), with a different READ side:
//
//   The module sends 720x576 at 50 Hz as BT.656 (8 bit, Cb Y Cr Y at twice the pixel clock, 54 MHz);
//   bt656_video recovers RGB888 + data enable; the picture is stored as RGB332 in this module's own
//   buffer (720 x 576 x 8 bit = 414,720 bytes of block RAM).  The X16's output timing is VERA's
//   640x480 at 59.5 Hz and never changes (no monitor resync): the buffer is read cropped to its
//   centre, X0 = 40 .. 679 and Y0 = 48 .. 527 (40 pixels cut on each side, 48 lines at the top and the
//   bottom), one buffer pixel per VERA pixel.  The two frame rates are not locked (a slow tear line
//   is possible, as on the MEGA65).  While show_linux = 1 the buffer replaces the X16's picture;
//   the core's signals are delayed by one clock either way (the buffer's read latency).
//
// Frame start on both sides: data enable low for longer than a line (vertical blank).
//`default_nettype none
module linux_fb_x16 #(
    parameter WIDTH = 720, HEIGHT = 576,          // the buffer = the module's picture
    parameter X0 = 40, Y0 = 48,                   // read window: X0..X0+639, Y0..Y0+479
    parameter RBLANK = 600                        // read side: > this many clocks without de = vblank
) (
    input  wire        bt_clk,                    // 54 MHz (on a BUFG)
    input  wire  [7:0] bt_d,
    input  wire        clk,                       // the core's pixel clock (VERA: 25 MHz)
    input  wire        show_linux,                // any clock (static)
    input  wire        cap_rise,                  // any clock (static): 1 = sample BT.656 on the rising edge
    input  wire        cap_uv,                    // any clock (static): Cr first
    output wire [31:0] diag,                      // bt_clk domain, quasi-static:
                                                  // frames(8) | lines(12) | flags(4) | px/line(11:4)
    input  wire        in_de, in_hs, in_vs,
    input  wire  [7:0] in_r, in_g, in_b,
    output reg         out_de = 1'b0, out_hs = 1'b0, out_vs = 1'b0,
    output wire  [7:0] out_r, out_g, out_b,
    output wire        linux_locked
);
    localparam PIXELS = WIDTH * HEIGHT;

    // ---------------------------------------------------------------- capture (both edges)
    reg [7:0] bt_r = 8'd0, bt_f = 8'd0, bt_fq = 8'd0, bt_q = 8'd0;
`ifdef VERILATOR
    always @(posedge bt_clk) bt_r <= bt_d;
    always @(negedge bt_clk) bt_f <= bt_d;
    always @(posedge bt_clk) bt_fq <= bt_f;
`else
    wire [7:0] q1, q2;
    genvar gi;
    generate for (gi = 0; gi < 8; gi = gi + 1) begin : cap
        IDDR #(.DDR_CLK_EDGE("SAME_EDGE_PIPELINED"), .INIT_Q1(1'b0), .INIT_Q2(1'b0), .SRTYPE("SYNC"))
            iddr_i (.Q1(q1[gi]), .Q2(q2[gi]), .C(bt_clk), .CE(1'b1), .D(bt_d[gi]), .R(1'b0), .S(1'b0));
    end endgenerate
    always @(*) begin bt_r = q1; bt_fq = q2; end
`endif
    (* ASYNC_REG = "TRUE" *) reg [1:0] rise_s = 2'b00, uv_s = 2'b00;
    always @(posedge bt_clk) begin
        rise_s <= {rise_s[0], cap_rise};
        uv_s   <= {uv_s[0], cap_uv};
        bt_q   <= rise_s[1] ? bt_r : bt_fq;
    end

    wire [23:0] rgb;
    wire        de_w, pv_w, fld_w, il_w, lock_i, yfirst;
    bt656_video video0 (.pclk(bt_clk), .rst_n(1'b1), .bt_d(bt_q), .uv_swap(uv_s[1]),
        .rgb(rgb), .de(de_w), .pv(pv_w), .field(fld_w), .il(il_w), .locked(lock_i), .y_first(yfirst));
    assign linux_locked = lock_i;

    // ---------------------------------------------------------------- write side (bt_clk)
    (* ram_style = "block" *) reg [7:0] fb [0:PIXELS-1];
    reg [11:0] wblank = 12'd0, wx = 12'd0, wy = 12'd0;
    reg [18:0] wrow = 19'd0;
    reg        de_d = 1'b0, we1 = 1'b0, seen_de = 1'b0;
    reg [18:0] wa1 = 19'd0;
    reg  [7:0] wd1 = 8'd0, frames = 8'd0;
    reg [11:0] lines_l = 12'd0, px_l = 12'd0;
    always @(posedge bt_clk) begin
        de_d <= de_w;
        we1 <= 1'b0;
        if (de_w) begin
            wblank <= 12'd0;
            seen_de <= 1'b1;
            if (pv_w) begin
                // (an interlaced source: field 1's lines go between field 0's)
                if (wx < WIDTH && (wy < HEIGHT - 1 || (wy < HEIGHT && !(il_w && fld_w)))) begin
                    we1 <= 1'b1;
                    wa1 <= (il_w && fld_w) ? wrow + WIDTH + wx : wrow + wx;
                    wd1 <= {rgb[23:21], rgb[15:13], rgb[7:6]};
                end
                if (wx != 12'hFFF) wx <= wx + 12'd1;
            end
        end else begin
            wx <= 12'd0;
            if (de_d) begin                                     // end of a line
                px_l <= wx;
                if (il_w) begin
                    if (wy < 12'd4094) wy <= wy + 12'd2;
                    if (wy < HEIGHT - 2) wrow <= wrow + 2 * WIDTH;
                end else begin
                    if (wy != 12'hFFF) wy <= wy + 12'd1;
                    if (wy < HEIGHT) wrow <= wrow + WIDTH;
                end
            end
            if (wblank != 12'hFFF) wblank <= wblank + 12'd1;
            if (wblank > 12'd3000) begin wy <= 12'd0; wrow <= 19'd0; end   // vblank
            if (wblank == 12'd3001) begin
                frames <= frames + 8'd1;
                lines_l <= wy;
            end
        end
        if (we1) fb[wa1] <= wd1;
    end
    assign diag = {frames, lines_l, rise_s[1], seen_de, yfirst, lock_i, px_l[11:4]};

    // ---------------------------------------------------------------- read side (clk): the centre window
    (* ASYNC_REG = "TRUE" *) reg [1:0] sel_s = 2'b00;
    reg  [7:0] rdata = 8'd0;
    reg [18:0] raddr = Y0 * WIDTH + X0, rowbase = Y0 * WIDTH + X0;
    reg [11:0] rblank = 12'd0;
    reg        rde_d = 1'b0;
    reg  [7:0] d_r = 8'd0, d_g = 8'd0, d_b = 8'd0;
    always @(posedge clk) begin
        sel_s <= {sel_s[0], show_linux};
        rdata <= fb[raddr];
        rde_d <= in_de;
        if (in_de) begin
            rblank <= 12'd0;
            raddr <= raddr + 19'd1;
        end else begin
            if (rblank != 12'hFFF) rblank <= rblank + 12'd1;
            if (rde_d) begin                                     // end of a line: next buffer row
                rowbase <= rowbase + WIDTH;
                raddr <= rowbase + WIDTH;
            end
            if (rblank > RBLANK) begin                           // vertical blank: back to the top
                rowbase <= Y0 * WIDTH + X0;
                raddr <= Y0 * WIDTH + X0;
            end
        end
        out_de <= in_de; out_hs <= in_hs; out_vs <= in_vs;
        d_r <= in_r; d_g <= in_g; d_b <= in_b;
    end
    // RGB332 -> 8 bits per channel by bit replication
    assign out_r = sel_s[1] ? {rdata[7:5], rdata[7:5], rdata[7:6]} : d_r;
    assign out_g = sel_s[1] ? {rdata[4:2], rdata[4:2], rdata[4:3]} : d_g;
    assign out_b = sel_s[1] ? {rdata[1:0], rdata[1:0], rdata[1:0], rdata[1:0]} : d_b;
endmodule

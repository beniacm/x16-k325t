//`default_nettype none
// k325t_x16_top.v -- board top 2: the X16-compatible machine on the QMTech XC7K325T CM4 carrier with
// a Radxa CM3 (x16_board.v + MMCM + HDMI + ICAPE2).  Clocks from one MMCM (VCO 1000 MHz):
//   CLKOUT0 /62.5 = 16 MHz (CPU side), CLKOUT1 /4 = 250 MHz (TMDS), CLKOUT2 /40 = 25 MHz (VERA,
//   pixel, audio), CLKOUT4 /10 = 100 MHz (SD emulator, bridge SD side).  Top 3: the bridge front end
//   runs at 162.5 MHz from a second MMCM fed by the 100 MHz clock (100 x 8.125 = VCO 812.5, /5),
//   near the MEGA65's 162 MHz; until top 2 it was CLKOUT3 /6 = 166.67 MHz with 0.082 ns slack.
//   SW3 resets the machine only; the MMCM locks reset everything.
//   The module's picture (only with `define X16_LINUX_FB, build variable X16_LINUX_FB=1): BT.656 on
//   bt_clk / bt_d (Radxa CM3 pins as the MEGA65 top) -> linux_fb_x16.  Without it (the default) the
//   two ports stay plain inputs without a load (no pull, as before: a module in the old one-HDMI mode
//   still drives them) and the block RAM of the picture buffer holds 1 MB of banked RAM instead of 512 KB.
module k325t_x16_top (
    input  wire       clk_in,
    input  wire       reset_button,
    output wire [2:0] led,
    output wire [2:0] tmds_data_p,
    output wire [2:0] tmds_data_n,
    output wire       tmds_clk_p,
    output wire       tmds_clk_n,
    input  wire       rk_sck,
    input  wire       rk_cs_n,
    input  wire       rk_mosi,
    output wire       rk_miso,
    input  wire       bt_clk,                // without X16_LINUX_FB: inputs, unused
    input  wire [7:0] bt_d,                  // BT.656 data (Radxa CM3 VOP_BT656_M1)
    inout  wire [3:0] qspi_db,               // configuration flash (S25FL128L): only the module's
    output wire       qspi_csn);             // pass-through (bridge 0x50) uses it; CCLK via STARTUPE2

    wire clk_fb, clk_fb_b, c16_u, c250_u, c25_u, cbr_u, c100_u, locked;
    wire clk16, clk250, clk25, clkbr, clk100;
    MMCME2_BASE #(
        .BANDWIDTH("OPTIMIZED"), .CLKIN1_PERIOD(20.0), .DIVCLK_DIVIDE(1), .CLKFBOUT_MULT_F(20.0),
`ifdef X16_TRIAL_CLK0_DIV
        // timing trial only (never a board build): the CPU-side clock at 1000 MHz / X16_TRIAL_CLK0_DIV
        .CLKOUT0_DIVIDE_F(`X16_TRIAL_CLK0_DIV), .CLKOUT1_DIVIDE(4), .CLKOUT2_DIVIDE(40), .CLKOUT3_DIVIDE(6),
`else
        .CLKOUT0_DIVIDE_F(62.5), .CLKOUT1_DIVIDE(4), .CLKOUT2_DIVIDE(40), .CLKOUT3_DIVIDE(6),
`endif
        .CLKOUT4_DIVIDE(10)
    ) mmcm (
        .CLKIN1(clk_in), .CLKFBIN(clk_fb_b), .CLKFBOUT(clk_fb), .CLKFBOUTB(),
        .CLKOUT0(c16_u), .CLKOUT0B(), .CLKOUT1(c250_u), .CLKOUT1B(), .CLKOUT2(c25_u), .CLKOUT2B(),
        .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(c100_u), .CLKOUT5(), .CLKOUT6(),
        .LOCKED(locked), .PWRDWN(1'b0), .RST(1'b0));
    BUFG b_fb  (.I(clk_fb), .O(clk_fb_b));
`ifdef X16_TURBO
    // turbo build: clk16 and clkf = 3 x clk16 from their own MMCM (VCO 1200 MHz: /75 = 16, /25 = 48 MHz), so
    // every third clkf edge is a clk16 edge; MMCM 1's CLKOUT0 is then unused.
    wire clk_fb3, clk_fb3_b, c16t_u, cf_u, locked3, clkf;
    // X16_TURBO_K = 4: clkf = 64 MHz (VCO 640 MHz: /40 = 16, /10 = 64); 5: 80 MHz (VCO 800: /50 = 16, /10 = 80)
    MMCME2_BASE #(
`ifdef X16_TURBO_K5
        .BANDWIDTH("OPTIMIZED"), .CLKIN1_PERIOD(20.0), .DIVCLK_DIVIDE(1), .CLKFBOUT_MULT_F(16.0),
        .CLKOUT0_DIVIDE_F(50.0), .CLKOUT1_DIVIDE(10)
`elsif X16_TURBO_K4
        .BANDWIDTH("OPTIMIZED"), .CLKIN1_PERIOD(20.0), .DIVCLK_DIVIDE(5), .CLKFBOUT_MULT_F(64.0),
        .CLKOUT0_DIVIDE_F(40.0), .CLKOUT1_DIVIDE(10)
`else
        .BANDWIDTH("OPTIMIZED"), .CLKIN1_PERIOD(20.0), .DIVCLK_DIVIDE(1), .CLKFBOUT_MULT_F(24.0),
        .CLKOUT0_DIVIDE_F(75.0), .CLKOUT1_DIVIDE(25)
`endif
    ) mmcm16 (
        .CLKIN1(clk_in), .CLKFBIN(clk_fb3_b), .CLKFBOUT(clk_fb3), .CLKFBOUTB(),
        .CLKOUT0(c16t_u), .CLKOUT0B(), .CLKOUT1(cf_u), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(),
        .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .LOCKED(locked3), .PWRDWN(1'b0), .RST(1'b0));
    BUFG b_fb3 (.I(clk_fb3), .O(clk_fb3_b));
    BUFG b_16  (.I(c16t_u), .O(clk16));
    BUFG b_f   (.I(cf_u),   .O(clkf));
    // MMCM 1's 16 MHz output keeps one flip-flop, so that the main constraint file's clk16 (and its
    // max_delay lines) still name an existing clock; nothing uses it
    wire clk16_unused;
    BUFG b_16u (.I(c16_u), .O(clk16_unused));
    (* DONT_TOUCH = "true" *) reg keep16 = 1'b0;
    always @(posedge clk16_unused) keep16 <= !keep16;
`else
    BUFG b_16  (.I(c16_u),  .O(clk16));
`endif
    BUFG b_250 (.I(c250_u), .O(clk250));
    BUFG b_25  (.I(c25_u),  .O(clk25));
    BUFG b_100 (.I(c100_u), .O(clk100));

    wire clk_fb2, clk_fb2_b, locked2;
    MMCME2_BASE #(
        .BANDWIDTH("OPTIMIZED"), .CLKIN1_PERIOD(10.0), .DIVCLK_DIVIDE(1), .CLKFBOUT_MULT_F(8.125),
        .CLKOUT0_DIVIDE_F(5.0)
    ) mmcm_br (
        .CLKIN1(clk100), .CLKFBIN(clk_fb2_b), .CLKFBOUT(clk_fb2), .CLKFBOUTB(),
        .CLKOUT0(cbr_u), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(),
        .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .LOCKED(locked2), .PWRDWN(1'b0), .RST(!locked));
    BUFG b_fb2 (.I(clk_fb2), .O(clk_fb2_b));
    BUFG b_br  (.I(cbr_u),  .O(clkbr));
`ifdef X16_LINUX_FB
    localparam LINUX_FB = 1;
    wire bt_clk_b;
    BUFG btclk_bufg (.I(bt_clk), .O(bt_clk_b));
    wire [7:0] bt_d_i = bt_d;
`else
    localparam LINUX_FB = 0;
    wire bt_clk_b = 1'b0;
    wire [7:0] bt_d_i = 8'd0;
`endif

    wire [7:0]  r, g, b;
    wire        hs, vs, de, pcm_clken, pcm_acr, rst25, iprog_toggle, mreset, active;
    wire [15:0] pcm_l, pcm_r;
    wire [31:0] iprog_addr;
    wire        fl_act, fl_sck, fl_cs_n, fl_mosi;

`ifdef X16_TURBO
    x16_board #(.LINUX_FB(LINUX_FB)) board (
        .clk16(clk16), .clkf(clkf), .clk25(clk25), .clk100(clk100), .clkbr(clkbr), .rst_async(!locked || !locked2 || !locked3),
`else
    x16_board #(.LINUX_FB(LINUX_FB)) board (
        .clk16(clk16), .clk25(clk25), .clk100(clk100), .clkbr(clkbr), .rst_async(!locked || !locked2),
`endif
        .sw_reset(!reset_button),
        .rk_sck(rk_sck), .rk_cs_n(rk_cs_n), .rk_mosi(rk_mosi), .rk_miso(rk_miso),
        .bt_clk(bt_clk_b), .bt_d(bt_d_i),
        .hdmi_r(r), .hdmi_g(g), .hdmi_b(b), .hdmi_hs(hs), .hdmi_vs(vs), .hdmi_de(de),
        .pcm_clken(pcm_clken), .pcm_l(pcm_l), .pcm_r(pcm_r), .pcm_acr(pcm_acr), .rst25_out(rst25),
        .iprog_toggle(iprog_toggle), .iprog_addr(iprog_addr), .machine_reset_out(mreset),
        .flash_active(fl_act), .flash_sck(fl_sck), .flash_cs_n(fl_cs_n), .flash_mosi(fl_mosi),
        .flash_miso(qspi_db[1]),
        .bridge_active(active),
        .dbg_sync(), .dbg_ce(), .dbg_addr(), .dbg_rom_bank());

    hdmi_out_m1 hdmi (
        .clk25(clk25), .clk250(clk250), .rst(rst25),
        .vga_r(r), .vga_g(g), .vga_b(b), .vga_hs(hs), .vga_vs(vs), .vga_de(de),
        .pcm_clken(pcm_clken), .pcm_l(pcm_l), .pcm_r(pcm_r), .pcm_acr(pcm_acr),
        .tmds_data_p(tmds_data_p), .tmds_data_n(tmds_data_n), .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n));

    rk_iprog iprog (.clk(clk25), .iprog_toggle(iprog_toggle), .iprog_addr(iprog_addr));

    // Configuration flash: the module's x1 SPI pass-through (rk_bridge 0x50, as in the MEGA65 core:
    // DQ0 = MOSI, DQ1 = MISO, DQ2 / DQ3 = WP# / HOLD# held high during a frame); idle otherwise
    // (CS# high, data pins released).  CCLK is the FPGA's configuration clock pin, reached only
    // through STARTUPE2.USRCCLKO.
    STARTUPE2 #(.PROG_USR("FALSE"), .SIM_CCLK_FREQ(10.0)) startup (
        .CFGCLK(), .CFGMCLK(), .EOS(), .PREQ(),
        .CLK(1'b0), .GSR(1'b0), .GTS(1'b0), .KEYCLEARB(1'b0), .PACK(1'b0),
        .USRCCLKO(fl_act ? fl_sck : 1'b0), .USRCCLKTS(1'b0), .USRDONEO(1'b1), .USRDONETS(1'b1));
    assign qspi_csn   = fl_act ? fl_cs_n : 1'b1;
    assign qspi_db[0] = fl_act ? fl_mosi : 1'bz;
    assign qspi_db[1] = 1'bz;
    assign qspi_db[2] = fl_act ? 1'b1 : 1'bz;
    assign qspi_db[3] = fl_act ? 1'b1 : 1'bz;

    reg [24:0] heartbeat = 25'd0;
    always @(posedge clk25) heartbeat <= heartbeat + 25'd1;
    assign led = {active, !mreset, heartbeat[24]};
endmodule

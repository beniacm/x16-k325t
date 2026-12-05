//`default_nettype none
// k325t_top.v -- milestone 1 for the QMTech XC7K325T CM4 carrier with a Radxa CM3:
// VERA alone on HDMI (J11), programmed by the M1 sequencer, the Rockchip bridge on the CM4 bus.
//   50 MHz (F22) -> MMCM, VCO 1000 MHz (fractional division only on CLKOUT0, in 1/8 steps):
//     CLKOUT0 /62.5 =  16 MHz      CPU side (8 MHz CPU cycles of two clocks)
//     CLKOUT1 /4    = 250 MHz      TMDS bit clock (fabric 10:1 serialiser, as the MEGA65 top)
//     CLKOUT2 /40   =  25 MHz      VERA + pixel clock + audio path (25.000 MHz exactly)
//     CLKOUT3 /6    = 166.67 MHz   rk_bridge SPI front end (MEGA65: 162.7 MHz)
//   SW3 (reset_button, active low) restarts the program; LEDs: heartbeat, done, bridge active.
// The configuration flash is not connected (no flash pass-through in this core); rk_iprog
// lets the module reload another flash slot (m65ctl core mega65 -> slot 0).
module k325t_top #(
    parameter PROG_FILE = "m1_program.hex"
) (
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
    output wire       rk_miso);

    wire clk_fb, clk_fb_b, c250_u, c25_u, c16_u, cbr_u, locked;
    wire clk250, clk25, clk16, clkbr;

    MMCME2_BASE #(
        .BANDWIDTH("OPTIMIZED"), .CLKIN1_PERIOD(20.0), .DIVCLK_DIVIDE(1), .CLKFBOUT_MULT_F(20.0),
        .CLKOUT0_DIVIDE_F(62.5), .CLKOUT1_DIVIDE(4), .CLKOUT2_DIVIDE(40), .CLKOUT3_DIVIDE(6)
    ) mmcm (
        .CLKIN1(clk_in), .CLKFBIN(clk_fb_b), .CLKFBOUT(clk_fb), .CLKFBOUTB(),
        .CLKOUT0(c16_u), .CLKOUT0B(), .CLKOUT1(c250_u), .CLKOUT1B(), .CLKOUT2(c25_u), .CLKOUT2B(),
        .CLKOUT3(cbr_u), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .LOCKED(locked), .PWRDWN(1'b0), .RST(1'b0));
    BUFG b_fb  (.I(clk_fb), .O(clk_fb_b));
    BUFG b_250 (.I(c250_u), .O(clk250));
    BUFG b_25  (.I(c25_u),  .O(clk25));
    BUFG b_16  (.I(c16_u),  .O(clk16));
    BUFG b_br  (.I(cbr_u),  .O(clkbr));

    // MMCM lock resets everything; SW3 only the machine (m1_system.rst_machine), never the HDMI
    // encoder, so a reset does not make the sink lose the signal
    wire rst_async = !locked;
    (* ASYNC_REG = "TRUE" *) reg [1:0] btn_s = 2'b11;
    always @(posedge clk16) btn_s <= {btn_s[0], reset_button};

    wire [7:0]  r, g, b;
    wire        hs, vs, de, pcm_clken, pcm_acr, rst25, done, active, iprog_toggle;
    wire [15:0] pcm_l, pcm_r;
    wire [31:0] iprog_addr;

    m1_system #(.PROG_FILE(PROG_FILE)) sys (
        .clk16(clk16), .clk25(clk25), .clkbr(clkbr), .rst_async(rst_async), .rst_machine(!btn_s[1]),
        .rk_sck(rk_sck), .rk_cs_n(rk_cs_n), .rk_mosi(rk_mosi), .rk_miso(rk_miso),
        .hdmi_r(r), .hdmi_g(g), .hdmi_b(b), .hdmi_hs(hs), .hdmi_vs(vs), .hdmi_de(de),
        .pcm_clken(pcm_clken), .pcm_l(pcm_l), .pcm_r(pcm_r), .pcm_acr(pcm_acr), .rst25_out(rst25),
        .iprog_toggle(iprog_toggle), .iprog_addr(iprog_addr), .done(done), .bridge_active(active),
        .vera_sample_l(), .vera_sample_r(), .vera_sample_strobe(), .pc_out());

    hdmi_out_m1 hdmi (
        .clk25(clk25), .clk250(clk250), .rst(rst25),
        .vga_r(r), .vga_g(g), .vga_b(b), .vga_hs(hs), .vga_vs(vs), .vga_de(de),
        .pcm_clken(pcm_clken), .pcm_l(pcm_l), .pcm_r(pcm_r), .pcm_acr(pcm_acr),
        .tmds_data_p(tmds_data_p), .tmds_data_n(tmds_data_n), .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n));

    rk_iprog iprog (.clk(clk25), .iprog_toggle(iprog_toggle), .iprog_addr(iprog_addr));

    reg [24:0] heartbeat = 25'd0;
    always @(posedge clk25) heartbeat <= heartbeat + 25'd1;
    assign led = {active, done, heartbeat[24]};
endmodule

//`default_nettype none
// m1_system.v -- milestone 1 without the board-specific parts (MMCM, HDMI encoder, serialiser,
// ICAPE2): the M1 core, the Rockchip bridge and their glue.  Simulated as a whole (the bridge
// converted to Verilog by GHDL); k325t_top.v adds the rest.
//   bridge ctrl b0 (INPUT frame; m65d "reset", m65_bootreset) -> restart the program
//   bridge ctrl b1 (RESTORE; m65ctl restore 1/0)               -> marker red / tone 2 kHz
//   STATUS 52 = core id 5; 60..63 = the VERA version read back over the bus ('V' 48 0 1);
//   64..71 = "M1", program counter, {restore, done}, 0, VSYNC count (see doc/m1.md)
module m1_system #(
    parameter PROG_FILE  = "m1_program.hex",
    parameter PROG_WORDS = 86016
) (
    input  wire        clk16,
    input  wire        clk25,
    input  wire        clkbr,
    input  wire        rst_async,          // MMCM not locked: everything (video clocking included)
    input  wire        rst_machine,        // SW3: the machine only (sequencer), never the video path

    input  wire        rk_sck, rk_cs_n, rk_mosi,
    output wire        rk_miso,

    output wire  [7:0] hdmi_r, hdmi_g, hdmi_b,
    output wire        hdmi_hs, hdmi_vs, hdmi_de,
    output wire        pcm_clken,
    output wire [15:0] pcm_l, pcm_r,
    output wire        pcm_acr,
    output wire        rst25_out,

    output wire        iprog_toggle,
    output wire [31:0] iprog_addr,
    output wire        done,
    output wire        bridge_active,

    // simulation taps
    output wire [23:0] vera_sample_l, vera_sample_r,
    output wire        vera_sample_strobe,
    output wire [16:0] pc_out);

    // ---- resets
    (* ASYNC_REG = "TRUE" *) reg [2:0] r16 = 3'b111;
    (* ASYNC_REG = "TRUE" *) reg [2:0] r25 = 3'b111;
    always @(posedge clk16 or posedge rst_async) if (rst_async) r16 <= 3'b111; else r16 <= {r16[1:0], rst_machine};
    always @(posedge clk25 or posedge rst_async) if (rst_async) r25 <= 3'b111; else r25 <= {r25[1:0], 1'b0};
    wire rst25 = r25[2];
    assign rst25_out = rst25;

    // ---- bridge (ctrl comes out already synchronised into cpuclk = clk16)
    wire [7:0] ctrl;
    reg  [7:0] ctrl_q = 8'd0;
    always @(posedge clk16) ctrl_q <= ctrl;
    wire rst16 = r16[2] | ctrl_q[0];

    wire [31:0] diag;
    reg  [15:0] vsync_count = 16'd0;
    reg         vs_d = 1'b0;
    always @(posedge clk25) begin
        vs_d <= hdmi_vs;
        if (hdmi_vs && !vs_d) vsync_count <= vsync_count + 16'd1;
    end

    rk_bridge_m1 bridge (                 // generics: CORE_ID x"05", BIT_CLKS 79 (defaults)
        .clk(clkbr), .cpuclk(clk16),
        .spi_sck(rk_sck), .spi_cs_n(rk_cs_n), .spi_mosi(rk_mosi), .spi_miso(rk_miso),
        .ctrl(ctrl),
        .video_diag({diag[7:0], diag[15:8], diag[23:16], diag[31:24]}),
        .video_diag2({16'h4D31, pc_out[15:0], 6'd0, ctrl_q[1], done, 8'h00, vsync_count}),
        .iprog_toggle(iprog_toggle), .iprog_addr(iprog_addr),
        .spi_active(bridge_active));

    m1_core #(.PROG_FILE(PROG_FILE), .PROG_WORDS(PROG_WORDS)) core (
        .clk16(clk16), .rst16(rst16), .restore16(ctrl_q[1]),
        .clk25(clk25), .rst25(rst25),
        .hdmi_r(hdmi_r), .hdmi_g(hdmi_g), .hdmi_b(hdmi_b),
        .hdmi_hs(hdmi_hs), .hdmi_vs(hdmi_vs), .hdmi_de(hdmi_de),
        .pcm_clken(pcm_clken), .pcm_l(pcm_l), .pcm_r(pcm_r), .pcm_acr(pcm_acr),
        .vera_sample_l(vera_sample_l), .vera_sample_r(vera_sample_r),
        .vera_sample_strobe(vera_sample_strobe),
        .diag(diag), .done(done), .pc_out(pc_out), .vera_irq_n());
endmodule

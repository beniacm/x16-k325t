// x16_vera_adapter.v - the only file that knows VERA's bus interface (x16-k325t, milestone 2).
// If vera/rtl changes its CPU-side interface, only this module changes.
//
// CPU side (clk16): one 8 MHz CPU cycle = two clk16 periods (phi2 = 0, then 1).  'cs' is high for
// the whole CPU cycle that accesses $9F20-$9F3F (x16_sys raises it only in the completing cycle), with
// a / d / we held for the cycle.  vera_cpu_port (vera/rtl) makes VERA's strobe levels from it: on at
// the edge into PHI2 high, off at the end of the cycle, so VERA sees exactly one strobe per access.
//
// SAMPLED = 1 (default, synthesis): x16_sys runs the port's PHI2 window in the first half of the CPU
// cycle and the CPU uses rddata_q (the port's ASYNC_REG sample) at the cycle end.
// SAMPLED = 0 (the milestone-2 simulations): the description below.
// Read data: the 65C02 latches the data bus at the end of PHI2.  vera_cpu_port's own rddata_q is that
// sample, but it becomes visible only after the edge, while the CPU core consumes its data input AT
// the edge.  So 'q' is VERA's read mux (bus_rddata, clk25 registers selected by the live address)
// taken combinationally; the CPU's registers sample it at the cycle-end edge.  On the FPGA this is an
// asynchronous clk25 -> clk16 path (see doc/m2.md, synthesis list): VERA's registers settle in its
// clock while the strobe is high, as on the real bus.
//
// Audio: VERA's DAC sample is {psg + pcm (17 bits), 7'b0} (vera/rtl/audio/audio.v); audio17_* is the
// 17-bit sum.
`default_nettype none

module x16_vera_adapter #(parameter SAMPLED = 1) (
    input  wire        clk16,
    input  wire        phi2,
    input  wire        cs,
    input  wire        we,
    input  wire  [4:0] a,
    input  wire  [7:0] d,
    output wire  [7:0] q,
    input  wire        clk25,
    input  wire        reset,         // machine reset (clk16 level): VERA's ext_reset (t3f)
    output wire        irq_n,
    output wire  [3:0] vid_r, vid_g, vid_b,
    output wire        vid_hs, vid_vs, vid_de,
    output wire        sd_sck, sd_mosi, sd_cs_n,
    input  wire        sd_miso,
    output wire signed [16:0] audio17_l, audio17_r,
    output wire        audio_strobe
);
    wire       bus_read, bus_write;
    wire [4:0] bus_a, bus_rdaddr, bus_wraddr;
    wire [7:0] bus_wrdata, bus_rddata;
    wire [23:0] smp_l, smp_r;

    wire [7:0] rddata_q;
    vera_cpu_port port(.clk(clk16), .phi2(phi2), .cs(cs), .we(we), .a(a), .d(d), .rddata_q(rddata_q),
        .bus_read(bus_read), .bus_write(bus_write), .bus_a(bus_a), .bus_rdaddr(bus_rdaddr),
        .bus_wraddr(bus_wraddr), .bus_wrdata(bus_wrdata), .bus_rddata(bus_rddata));

    vera_top #(.RECONFIG_RESET(1)) vera(.clk25(clk25), .ext_reset(reset),
        .bus_read(bus_read), .bus_write(bus_write), .bus_a(bus_a), .bus_rdaddr(bus_rdaddr),
        .bus_wraddr(bus_wraddr), .bus_wrdata(bus_wrdata), .bus_rddata(bus_rddata), .extbus_irq_n(irq_n),
        .vga_r(), .vga_g(), .vga_b(), .vga_hsync(), .vga_vsync(),
        .spi_sck(sd_sck), .spi_mosi(sd_mosi), .spi_miso(sd_miso), .spi_ssel_n_sd(sd_cs_n),
        .audio_lrck(), .audio_bck(), .audio_data(), .fpga_reconfigure(),
        .hdmi_r(vid_r), .hdmi_g(vid_g), .hdmi_b(vid_b), .hdmi_hsync(vid_hs), .hdmi_vsync(vid_vs),
        .hdmi_de(vid_de),
        .audio_sample_l(smp_l), .audio_sample_r(smp_r), .audio_sample_strobe(audio_strobe));

    assign q = SAMPLED ? rddata_q : bus_rddata;
    assign audio17_l = smp_l[23:7];
    assign audio17_r = smp_r[23:7];
endmodule

`default_nettype wire

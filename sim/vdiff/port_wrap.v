// port_wrap.v -- the port as the differential test sees it: vera_cpu_port (CPU clock domain,
// 16 MHz = two clocks per 8 MHz CPU cycle) + vera_top.  The harness drives the CPU request
// (cs, we, a, d) like a 65C02 and the 16 MHz clock; phi2 toggles on every clock.
module port_wrap #(parameter RECONFIG_RESET = 0) (
    input  wire       clk25,
    input  wire       clk16,
    input  wire       cs,
    input  wire       we,
    input  wire [4:0] a,
    input  wire [7:0] d,
    output wire [7:0] rddata,       // combinational read data (VERA's read mux)
    output wire [7:0] rddata_q,     // vera_cpu_port's sample at the end of the strobe: what the CPU uses
    output wire       bus_read,
    output wire       extbus_irq_n,
    output wire [3:0] vga_r, vga_g, vga_b,
    output wire       vga_hsync, vga_vsync,
    output wire       spi_sck, spi_mosi, spi_ssel_n_sd,
    input  wire       spi_miso,
    output wire       audio_lrck, audio_bck, audio_data);

    reg phi2 = 1'b0;
    always @(posedge clk16) phi2 <= !phi2;

    wire       bus_write;
    wire [4:0] bus_a, bus_rdaddr, bus_wraddr;
    wire [7:0] bus_wrdata;

    vera_cpu_port cp(
        .clk(clk16), .phi2(phi2), .cs(cs), .we(we), .a(a), .d(d), .rddata_q(rddata_q),
        .bus_read(bus_read), .bus_write(bus_write), .bus_a(bus_a), .bus_rdaddr(bus_rdaddr),
        .bus_wraddr(bus_wraddr), .bus_wrdata(bus_wrdata), .bus_rddata(rddata));

    vera_top #(.RECONFIG_RESET(RECONFIG_RESET)) vt(
        .clk25(clk25), .ext_reset(1'b0),
        .bus_read(bus_read), .bus_write(bus_write), .bus_a(bus_a), .bus_rdaddr(bus_rdaddr),
        .bus_wraddr(bus_wraddr), .bus_wrdata(bus_wrdata), .bus_rddata(rddata),
        .extbus_irq_n(extbus_irq_n),
        .vga_r(vga_r), .vga_g(vga_g), .vga_b(vga_b), .vga_hsync(vga_hsync), .vga_vsync(vga_vsync),
        .spi_sck(spi_sck), .spi_mosi(spi_mosi), .spi_miso(spi_miso), .spi_ssel_n_sd(spi_ssel_n_sd),
        .audio_lrck(audio_lrck), .audio_bck(audio_bck), .audio_data(audio_data),
        .fpga_reconfigure(),
        .hdmi_r(), .hdmi_g(), .hdmi_b(), .hdmi_hsync(), .hdmi_vsync(), .hdmi_de(),
        .audio_sample_l(), .audio_sample_r(), .audio_sample_strobe());
endmodule

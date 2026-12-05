//`default_nettype none
// m1_core.v -- milestone 1: VERA alone, programmed by a bus-cycle sequencer that stands in for
// the 65C02.  Everything except clocks, the HDMI encoder and the bridge.
//
// clk16 (16 MHz): CPU side.  One 8 MHz CPU cycle = 2 clk16 (phi2 = 0, 1).  The sequencer runs a
//   program from block RAM (m1_program.hex, made by tools/m1_program.py): one bus access per
//   two CPU cycles (like `sta abs` + a short gap), idles, a loop that follows the RESTORE line.
// clk25 (25.000 MHz): VERA, the picture, and the audio path to HDMI:
//   VERA's DAC samples (48828.125 Hz, 24 bit) -> 16 bit (bits 23:8) -> linear interpolation to
//   48000 Hz (output instant every 520 5/6 clocks; between the last two input samples, by the
//   clocks elapsed since the newer one / 512) -> pcm_* for vga_to_hdmi, plus the 1 kHz ACR pulse
//   (N = 6144, CTS = 25000 at a 25.000 MHz TMDS clock).
//
// Program word (16 bit):
//   00 rrrrr dddddddd  write register r (VERA $9F20 + r) with d
//   01 rrrrr ------ii  read register r, store into diag byte i
//   10 nnnnnnnnnnnnnn  idle n CPU cycles
//   11 00 ...          MARK: remember the next address as loop start; setup is done
//   11 01 ...          wait until RESTORE is held   11 10 ...  wait until RESTORE is released
//   11 11 ...          jump to the MARK

module m1_core #(
    parameter PROG_FILE  = "m1_program.hex",
    parameter PROG_WORDS = 86016
) (
    input  wire        clk16,
    input  wire        rst16,          // synchronous to clk16: restart the program
    input  wire        restore16,      // synchronous to clk16 (bridge ctrl b1)
    input  wire        clk25,
    input  wire        rst25,          // synchronous to clk25: audio path reset

    // HDMI picture (clk25)
    output reg   [7:0] hdmi_r,
    output reg   [7:0] hdmi_g,
    output reg   [7:0] hdmi_b,
    output reg         hdmi_hs,        // active high
    output reg         hdmi_vs,        // active high
    output reg         hdmi_de,

    // HDMI audio (clk25)
    output reg         pcm_clken,
    output reg  [15:0] pcm_l,
    output reg  [15:0] pcm_r,
    output reg         pcm_acr,

    // VERA's own samples (clk25, for simulation and diagnostics)
    output wire [23:0] vera_sample_l,
    output wire [23:0] vera_sample_r,
    output wire        vera_sample_strobe,

    // status (clk16)
    output reg  [31:0] diag,           // bytes read back by the program (VERA version: 'V' 48 0 1)
    output reg         done,           // setup finished
    output wire [16:0] pc_out,
    output wire        vera_irq_n);

    //////////////////////////////////////////////////////////////////////////
    // Sequencer (clk16)
    //////////////////////////////////////////////////////////////////////////
    (* rom_style = "block" *) reg [15:0] prog [0:PROG_WORDS-1];
    initial $readmemh(PROG_FILE, prog);

    reg        phi2 = 1'b0;
    reg [16:0] pc = 17'd0;
    reg [16:0] mark = 17'd0;
    reg [15:0] word = 16'd0;
    reg [13:0] idle = 14'd0;
    reg        req_cs = 1'b0, req_we = 1'b0;
    reg  [4:0] req_a = 5'd0;
    reg  [7:0] req_d = 8'd0;
    reg        rd_pend = 1'b0, rd_store = 1'b0;
    reg  [1:0] rd_idx = 2'd0, st_idx = 2'd0;
    wire [7:0] rddata_q;

    assign pc_out = pc;

    always @(posedge clk16) begin
        if (rst16) begin
            phi2 <= 1'b0;
            pc <= 17'd0; mark <= 17'd0; idle <= 14'd0;
            req_cs <= 1'b0; req_we <= 1'b0; req_a <= 5'd0; req_d <= 8'd0;
            rd_pend <= 1'b0; rd_store <= 1'b0;
            diag <= 32'd0; done <= 1'b0;
        end else begin
            phi2 <= !phi2;
            if (!phi2) begin
                word <= prog[pc];                       // fetch in the first half of the cycle
            end else begin
                // end of a CPU cycle: set up the next one
                req_cs <= 1'b0; req_we <= 1'b0;
                rd_store <= rd_pend; st_idx <= rd_idx; rd_pend <= 1'b0;
                if (rd_store) case (st_idx)                      // read data latched one clk ago
                    2'd0: diag[7:0]   <= rddata_q;
                    2'd1: diag[15:8]  <= rddata_q;
                    2'd2: diag[23:16] <= rddata_q;
                    2'd3: diag[31:24] <= rddata_q;
                endcase
                if (idle != 14'd0) begin
                    idle <= idle - 14'd1;
                end else begin
                    case (word[15:14])
                        2'b00: begin req_cs <= 1'b1; req_we <= 1'b1; req_a <= word[12:8]; req_d <= word[7:0];
                                     pc <= pc + 17'd1; idle <= 14'd1; end
                        2'b01: begin req_cs <= 1'b1; req_we <= 1'b0; req_a <= word[12:8];
                                     rd_pend <= 1'b1; rd_idx <= word[1:0];
                                     pc <= pc + 17'd1; idle <= 14'd1; end
                        2'b10: begin pc <= pc + 17'd1; idle <= (word[13:0] != 14'd0) ? word[13:0] - 14'd1 : 14'd0; end
                        2'b11: case (word[13:12])
                                   2'b00: begin mark <= pc + 17'd1; pc <= pc + 17'd1; done <= 1'b1; end
                                   2'b01: if (restore16)  pc <= pc + 17'd1;
                                   2'b10: if (!restore16) pc <= pc + 17'd1;
                                   2'b11: pc <= mark;
                               endcase
                    endcase
                end
            end
        end
    end

    //////////////////////////////////////////////////////////////////////////
    // VERA
    //////////////////////////////////////////////////////////////////////////
    wire       bus_read, bus_write;
    wire [4:0] bus_a, bus_rdaddr, bus_wraddr;
    wire [7:0] bus_wrdata, bus_rddata;

    vera_cpu_port cpu_port(
        .clk(clk16), .phi2(phi2), .cs(req_cs), .we(req_we), .a(req_a), .d(req_d),
        .rddata_q(rddata_q),
        .bus_read(bus_read), .bus_write(bus_write), .bus_a(bus_a), .bus_rdaddr(bus_rdaddr),
        .bus_wraddr(bus_wraddr), .bus_wrdata(bus_wrdata), .bus_rddata(bus_rddata));

    wire [3:0] v_r, v_g, v_b;
    wire       v_hs, v_vs, v_de;

    vera_top vera(
        .clk25(clk25), .ext_reset(1'b0),
        .bus_read(bus_read), .bus_write(bus_write), .bus_a(bus_a), .bus_rdaddr(bus_rdaddr),
        .bus_wraddr(bus_wraddr), .bus_wrdata(bus_wrdata), .bus_rddata(bus_rddata),
        .extbus_irq_n(vera_irq_n),
        .vga_r(), .vga_g(), .vga_b(), .vga_hsync(), .vga_vsync(),
        .spi_sck(), .spi_mosi(), .spi_miso(1'b1), .spi_ssel_n_sd(),
        .audio_lrck(), .audio_bck(), .audio_data(),
        .fpga_reconfigure(),
        .hdmi_r(v_r), .hdmi_g(v_g), .hdmi_b(v_b), .hdmi_hsync(v_hs), .hdmi_vsync(v_vs), .hdmi_de(v_de),
        .audio_sample_l(vera_sample_l), .audio_sample_r(vera_sample_r),
        .audio_sample_strobe(vera_sample_strobe));

    always @(posedge clk25) begin
        hdmi_r  <= {v_r, v_r};
        hdmi_g  <= {v_g, v_g};
        hdmi_b  <= {v_b, v_b};
        hdmi_hs <= v_hs;
        hdmi_vs <= v_vs;
        hdmi_de <= v_de;
    end

    //////////////////////////////////////////////////////////////////////////
    // Audio: 48828.125 Hz -> 48000 Hz, linear interpolation (clk25)
    //////////////////////////////////////////////////////////////////////////
    reg  signed [15:0] x0_l = 0, x1_l = 0, x0_r = 0, x1_r = 0;   // older, newer input sample
    reg         [8:0]  since = 9'd0;                              // clocks since the newer one
    reg         [12:0] out_acc = 13'd0;                           // + 6 per clock, output at 3125
    reg         [14:0] acr_cnt = 15'd0;
    reg                strobe_d = 1'b0;                           // sample outputs valid one clock after the strobe

    wire signed [16:0] d_l = x1_l - x0_l;
    wire signed [16:0] d_r = x1_r - x0_r;
    wire signed [26:0] p_l = d_l * $signed({1'b0, since});
    wire signed [26:0] p_r = d_r * $signed({1'b0, since});

    always @(posedge clk25) begin
        if (rst25) begin
            x0_l <= 0; x1_l <= 0; x0_r <= 0; x1_r <= 0; since <= 9'd0; strobe_d <= 1'b0;
            out_acc <= 13'd0; pcm_clken <= 1'b0; pcm_l <= 16'd0; pcm_r <= 16'd0;
            acr_cnt <= 15'd0; pcm_acr <= 1'b0;
        end else begin
            strobe_d <= vera_sample_strobe;
            if (strobe_d) begin
                // audio_sample_* were latched on the strobe: the DAC interface's new sample
                x0_l <= x1_l; x1_l <= vera_sample_l[23:8];
                x0_r <= x1_r; x1_r <= vera_sample_r[23:8];
                since <= 9'd0;
            end else if (since != 9'd511) begin
                since <= since + 9'd1;
            end

            pcm_clken <= 1'b0;
            if (out_acc >= 13'd3119) begin                  // 3125 - 6: fires every 520 5/6 clocks
                out_acc   <= out_acc + 13'd6 - 13'd3125;
                pcm_clken <= 1'b1;
                pcm_l     <= x0_l + p_l[24:9];
                pcm_r     <= x0_r + p_r[24:9];
            end else begin
                out_acc <= out_acc + 13'd6;
            end

            pcm_acr <= 1'b0;
            if (acr_cnt == 15'd24999) begin                  // 1 kHz = 128 fs / N
                acr_cnt <= 15'd0;
                pcm_acr <= 1'b1;
            end else begin
                acr_cnt <= acr_cnt + 15'd1;
            end
        end
    end

endmodule

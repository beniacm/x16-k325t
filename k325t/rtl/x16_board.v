//`default_nettype none
// x16_board.v (x16-k325t, board top 2 without MMCM / HDMI encoder / serialisers / ICAPE2): the X16
// machine (sys/x16_sys.v) with the Linux module's bridge, the SD emulator on VERA's SPI pins, the
// CORE_PUT mailbox, the 48 kHz audio path and the bridge status bytes.  Simulated as a whole
// (sim/x16b, the VHDL parts converted by GHDL); k325t_x16_top.v adds the board parts.
//
// Clocks (one MMCM): clk16 = CPU side, clk25 = VERA / pixel / audio, clk100 = SD emulator (8 x VERA's
// 12.5 MHz SCLK, SYNC_IN) and the bridge's cpuclk side, clkbr = bridge SPI front end.
// Resets:
//   rst_async     MMCM not locked: everything
//   machine reset (clk16): bridge INPUT ctrl b0 (m65d hold / reset), SW3, an SMC reset request (inside
//                 x16_sys), and after configuration until a complete ROM (256 KB) has been loaded
//                 over the bridge (ROM_PRELOADED = 1: not needed).  VERA, the SD emulator, the bridge
//                 and the HDMI path keep running through a machine reset (the X16's VERA has no
//                 reset input), so the video timing never jumps.
// Bridge STATUS (rk_bridge video_diag / video_diag2 / core_stat):
//   60  b0 toggles on every power-off request (SMC $01 $00), b1 toggles on every SMC reset request
//       (the machine resets itself, the ROM stays), b2 NVRAM dirty, b3 ROM valid (a whole ROM since
//       the last load began at address 0; kept across machine resets), b4 machine in reset,
//       b5 waiting for the first ROM load (after configuration), b6 Linux picture shown (VIDEO b0),
//       b7 CPU halted (mailbox 09 HALT; RAM_WRITE frames act only then)
//   61  mailbox slots free (0..2)        62  SMC activity LED ($05)        63  frames parsed (wraps)
//   64  'X'   65  interface version 6 (2: top 3; 3: + halt / RAM write, b7; 4: + SD_WNAK 0x16;
//       5: + RAM peek, mailbox 0A; 6: + STATUS 51 capabilities, banked RAM per build: 1 MB without
//       LINUX_FB)    66-67  VSYNC count    68-70  ROM bytes    71  dropped
//   51 (common header, rk_bridge port caps, a constant): b7 = 1 byte valid, b0 = 1 Linux picture present (LINUX_FB)
//   72..135  NVRAM shadow (64 bytes, rescanned continuously: read twice and compare)
//   136..139 linux_fb diagnostics (frames | lines(12) | flags(4) | px/line(11:4); 0 without LINUX_FB), 140..151 0
//            (builds with X16_CPU816 / X16_TURBO, define X16_CONFIG: 140 = the last CONFIG byte (mailbox 0B) as
//            received, 141 = the state in effect: b7 turbo option present, b6 CPU816 option present, b4 the
//            running CPU is the 65C816, b1:0 the CPU speed in effect; 142..151 0)
//   152..153 peek address (echo of the last mailbox 0A PEEK), 154 peek count (+1 when 156..219 hold
//            the 64 bytes from that address; wraps), 155 0, 156..219 the bytes (low RAM $0000-$9EFF;
//            addresses from $9F00 on read 0).  They come from a shadow of low RAM kept here from the
//            CPU's writes and the bridge's RAM_WRITE port (both start all zero, like sys/'s RAM, and
//            no other agent writes low RAM), so a peek never touches the running machine.
// Linux picture (top 3, LINUX_FB = 1 only): the module's 720x576 BT.656 picture in its own buffer
// (linux_fb_x16, 104 RAMB36), cropped to the centre 640x480 (40 px cut left / right, 48 lines top /
// bottom) and shown in VERA's frame instead of the X16's picture while VIDEO b0 = 1; VERA's timing never
// changes.  LINUX_FB = 0 (default): no picture buffer, bt_clk / bt_d unused, VIDEO is accepted and
// ignored (STATUS 59 still echoes it, 60 b6 and 136..139 read 0); the freed block RAM holds 1 MB of
// banked RAM (128 banks; banks 128-255 are open bus as in the official emulator).
module x16_board #(
    parameter LINUX_FB      = 0,            // 1: the Linux picture (linux_fb_x16) as in t3h
    parameter RAM_BANKS     = LINUX_FB ? 64 : 128,
    parameter HIRAM_OPEN    = LINUX_FB ? 0 : 1,
    parameter ROM_PRELOADED = 0,
    parameter ROM_HEX       = ""            // simulation only: ROM image in the bitstream / model
) (
    input  wire        clk16,
`ifdef X16_TURBO
    input  wire        clkf,                // 3 x clk16, phase-aligned (the turbo CPU side)
`endif
    input  wire        clk25,
    input  wire        clk100,
    input  wire        clkbr,
    input  wire        rst_async,
    input  wire        sw_reset,            // SW3 (any domain; synchronised)

    input  wire        rk_sck, rk_cs_n, rk_mosi,
    output wire        rk_miso,
    input  wire        bt_clk,              // BT.656 byte clock (54 MHz, on a BUFG)
    input  wire  [7:0] bt_d,

    output wire  [7:0] hdmi_r, hdmi_g, hdmi_b,
    output wire        hdmi_hs, hdmi_vs, hdmi_de,
    output wire        pcm_clken,
    output wire [15:0] pcm_l, pcm_r,
    output wire        pcm_acr,
    output wire        rst25_out,

    output wire        iprog_toggle,
    output wire [31:0] iprog_addr,
    // configuration flash pass-through (bridge 0x50; clkbr): to STARTUPE2 / the flash pins in the top
    output wire        flash_active, flash_sck, flash_cs_n, flash_mosi,
    input  wire        flash_miso,
    output wire        machine_reset_out,
    output wire        bridge_active,

    // simulation taps
    output wire        dbg_sync, dbg_ce,
    output wire [15:0] dbg_addr,
    output wire  [7:0] dbg_rom_bank);

    // ------------------------------------------------------------------ async reset per domain
    (* ASYNC_REG = "TRUE" *) reg [2:0] r16 = 3'b111;
    (* ASYNC_REG = "TRUE" *) reg [2:0] r25 = 3'b111;
    (* ASYNC_REG = "TRUE" *) reg [2:0] r100 = 3'b111;
    always @(posedge clk16  or posedge rst_async) if (rst_async) r16  <= 3'b111; else r16  <= {r16[1:0],  1'b0};
    always @(posedge clk25  or posedge rst_async) if (rst_async) r25  <= 3'b111; else r25  <= {r25[1:0],  1'b0};
    always @(posedge clk100 or posedge rst_async) if (rst_async) r100 <= 3'b111; else r100 <= {r100[1:0], 1'b0};
    wire rst16 = r16[2], rst25 = r25[2];
    assign rst25_out = rst25;

    // ------------------------------------------------------------------ bridge ctrl (cpuclk = clk100) -> clk16
    wire [7:0] ctrl;
    (* ASYNC_REG = "TRUE" *) reg [7:0] ctrl_s1 = 8'd0, ctrl_s2 = 8'd0;   // static levels: per-bit sync
    (* ASYNC_REG = "TRUE" *) reg [1:0] sw_s = 2'b00;
    always @(posedge clk16) begin
        ctrl_s1 <= ctrl; ctrl_s2 <= ctrl_s1;
        sw_s <= {sw_s[0], sw_reset};
    end

    // ------------------------------------------------------------------ mailbox
    wire        mb_we, mb_push;
    wire [10:0] mb_waddr, mb_len;
    wire  [7:0] mb_wdata;
    wire  [3:0] mb_free;
    wire        rom_we, kbd_valid, mse_valid, rtc_set, kbd_full;
    wire [18:0] rom_addr;
    wire  [7:0] rom_data, kbd_code, mse_byte, mb_frames, mb_dropped;
    wire [19:0] rom_bytes;
    wire        rom_valid;
    wire [55:0] rtc_set_time;
    wire [47:0] snes_btn;
    wire  [3:0] snes_present;
    wire        nv_we, nv_clear, ram_we, cpu_halt, cpu_halted, peek_req;
    wire [15:0] peek_addr;
    wire [20:0] ram_waddr;
    wire  [7:0] ram_wdata;
    wire  [5:0] nv_waddr;
    wire  [7:0] nv_wdata;

`ifdef X16_CONFIG
    // CONFIG (mailbox 0B): b4 = CPU select (kept until the next configuration; x16_sys takes it at its next
    // machine reset), b1:0 = CPU speed (0 = 8 MHz; cleared by every machine reset, also the SMC's)
    wire       cfg_we;
    wire [7:0] cfg_byte;
    reg  [7:0] cfg_last = 8'd0;
    reg        cfg_sel816 = 1'b0;
    reg  [2:0] cfg_speed = 3'd0;
    wire       cpu_is816;
    wire [2:0] speed_now;
`endif
    reg  rom_wait = (ROM_PRELOADED == 0);   // power-up: no ROM yet
    wire machine_reset = rst16 || ctrl_s2[0] || sw_s[1] || rom_wait;
    assign machine_reset_out = machine_reset;
    always @(posedge clk16) if (rom_valid) rom_wait <= 1'b0;

    x16_mailbox mbox(
        .clkbr(clkbr), .rx_we(mb_we), .rx_waddr(mb_waddr), .rx_wdata(mb_wdata), .rx_push(mb_push),
        .rx_len(mb_len), .rx_free(mb_free),
        .clk16(clk16), .machine_in_reset(machine_reset),
        .rom_we(rom_we), .rom_addr(rom_addr), .rom_data(rom_data), .rom_bytes(rom_bytes), .rom_valid(rom_valid),
        .snes_btn(snes_btn), .snes_present(snes_present),
        .nv_we(nv_we), .nv_waddr(nv_waddr), .nv_wdata(nv_wdata), .nv_clear(nv_clear),
        .ram_we(ram_we), .ram_waddr(ram_waddr), .ram_wdata(ram_wdata), .cpu_halt(cpu_halt),
        .peek_req(peek_req), .peek_addr(peek_addr),
        .kbd_valid(kbd_valid), .kbd_code(kbd_code), .kbd_full(kbd_full),
        .mse_valid(mse_valid), .mse_byte(mse_byte),
        .rtc_set(rtc_set), .rtc_set_time(rtc_set_time),
`ifdef X16_CONFIG
        .cfg_we(cfg_we), .cfg_byte(cfg_byte),
`endif
        .frames(mb_frames), .dropped(mb_dropped));

    // ------------------------------------------------------------------ machine
    genvar gi;
    wire [3:0] vr, vg, vb;
    wire       vhs, vvs, vde;
    wire signed [15:0] a_l, a_r;
    wire       a_strobe;
    wire       sd_sck, sd_mosi, sd_cs_n, sd_miso;
    wire       smc_poweroff, smc_reset_req, rtc_nv_dirty;
    wire [7:0] smc_led;

    x16_sys #(.ROM_BANKS(16), .ROM_HEX(ROM_HEX), .RAM_BANKS(RAM_BANKS), .HIRAM_OPEN(HIRAM_OPEN), .MIX_SHIFT(3)) sys(
        .clk16(clk16), .clk25(clk25), .reset_in(machine_reset),
        .rom_we(rom_we), .rom_addr(rom_addr), .rom_data(rom_data),
        .vid_r(vr), .vid_g(vg), .vid_b(vb), .vid_hs(vhs), .vid_vs(vvs), .vid_de(vde),
        .audio_l(a_l), .audio_r(a_r), .audio_strobe(a_strobe),
        .sd_sck(sd_sck), .sd_mosi(sd_mosi), .sd_cs_n(sd_cs_n), .sd_miso(sd_miso),
        .kbd_valid(kbd_valid), .kbd_code(kbd_code), .kbd_full(kbd_full),
        .mse_valid(mse_valid), .mse_byte(mse_byte), .pwr_long_press(1'b0),
        .smc_poweroff(smc_poweroff), .smc_reset_req(smc_reset_req), .smc_led(smc_led),
        .rtc_set(rtc_set), .rtc_set_time(rtc_set_time),
        .rtc_nv_addr(nv_scan), .rtc_nv_q(nv_q), .rtc_nv_dirty(rtc_nv_dirty), .rtc_nv_clear_dirty(nv_clear),
        .snes_btn(snes_btn), .snes_present(snes_present),
        .rtc_nv_we(nv_we), .rtc_nv_waddr(nv_waddr), .rtc_nv_wdata(nv_wdata),
        .cpu_halt(cpu_halt), .cpu_halted(cpu_halted),
        .ram_we(ram_we), .ram_waddr(ram_waddr), .ram_wdata(ram_wdata), .smc_nmi_req(),
        .nmi_button(ctrl_s2[1]),            // INPUT ctrl b1 (m65d `restore 1/0`, the viewer's NMI button)
`ifdef X16_CPU816
        .cpu_sel816(cfg_sel816), .cpu_is816(cpu_is816),
`endif
`ifdef X16_TURBO
        .clkf(clkf), .speed(cfg_speed), .speed_now(speed_now),
`endif
        .dbg_sync(dbg_sync), .dbg_ce(dbg_ce), .dbg_addr(dbg_addr), .dbg_we(cpu_wr), .dbg_wdata(cpu_wdata),
        .dbg_ram_bank(), .dbg_rom_bank(dbg_rom_bank), .dbg_irq_n());

    // ------------------------------------------------------------------ low-RAM shadow + peek (STATUS 152..219)
    // written exactly like sys/'s lowram (x16_sys.v: the bridge port while halted, else the CPU's
    // write at a < $9F00 -- $0000 / $0001 included); read only by the peek copier below
    wire       cpu_wr;
    wire [7:0] cpu_wdata;
    (* ram_style = "block" *) reg [7:0] shadow [0:40959];
    integer si;
    initial for (si = 0; si < 40960; si = si + 1) shadow[si] = 8'h00;
    // one write port (two write statements made Vivado fall back to 15,000 LUTs of LUTRAM)
    wire        sh_port = ram_we && cpu_halted && (ram_waddr < 21'h09F00);
`ifdef X16_TURBO
    // the bridge's RAM port (clk16 pulses) is taken once: at the clkf edge that is a clk16 edge
    reg  sh_t16 = 1'b0, sh_tf = 1'b0;
    reg  [1:0] sh_pos = 2'd0;
    always @(posedge clk16) sh_t16 <= !sh_t16;
    wire sh_chg = sh_t16 != sh_tf;
    wire [1:0] sh_pos_next = sh_chg ? 2'd1 : (sh_pos == 2'd2) ? 2'd0 : sh_pos + 2'd1;
    always @(posedge clkf) begin sh_tf <= sh_t16; sh_pos <= sh_pos_next; end
    wire sh_tick = (sh_pos_next == 2'd0);
`endif
    wire        sh_we   = sh_port || (cpu_wr && dbg_addr < 16'h9F00);
    wire [15:0] sh_wa   = sh_port ? ram_waddr[15:0] : dbg_addr;
    wire  [7:0] sh_wd   = sh_port ? ram_wdata : cpu_wdata;
`ifdef X16_TURBO
    always @(posedge clkf)                    // turbo: the CPU's writes (dbg_*) are in the clkf domain
        if (sh_we && (sh_port ? sh_tick : 1'b1)) shadow[sh_wa] <= sh_wd;
`else
    always @(posedge clk16)
        if (sh_we) shadow[sh_wa] <= sh_wd;
`endif
    reg  [15:0] pk_addr = 16'd0, pk_echo = 16'd0;
    reg   [6:0] pk_i = 7'd64;                 // 64 = idle
    reg   [6:0] pk_w = 7'd64;                 // the byte the read of the clock before belongs to
    reg   [7:0] pk_q = 8'd0, pk_cnt = 8'd0;
    reg   [7:0] pk_buf [0:63];
    wire [15:0] pk_ra = pk_addr + {9'd0, pk_i[5:0]};
    wire [15:0] pk_ra_c = (pk_ra < 16'h9F00) ? pk_ra : 16'h0;
    always @(posedge clk16) begin
        pk_q <= shadow[pk_ra_c];
        pk_w <= pk_i;
        if (pk_w < 7'd64) pk_buf[pk_w[5:0]] <= (pk_addr + {9'd0, pk_w[5:0]} < 16'h9F00) ? pk_q : 8'h00;
        if (peek_req) begin
            pk_addr <= peek_addr; pk_i <= 7'd0; pk_w <= 7'd64;
        end else if (pk_i < 7'd64) pk_i <= pk_i + 7'd1;
        if (pk_w == 7'd63 && !peek_req) begin   // the last byte lands now: publish
            pk_echo <= pk_addr; pk_cnt <= pk_cnt + 8'd1;
        end
    end
    wire [543:0] pk_flat;
    generate for (gi = 0; gi < 64; gi = gi + 1) begin : pkf
        assign pk_flat[511 - gi * 8 -: 8] = pk_buf[gi];
    end endgenerate
    assign pk_flat[543:512] = {pk_echo, pk_cnt, 8'd0};

    reg [7:0] c_r = 8'd0, c_g = 8'd0, c_b = 8'd0;
    reg       c_hs = 1'b0, c_vs = 1'b0, c_de = 1'b0;
    always @(posedge clk25) begin
        c_r <= {vr, vr}; c_g <= {vg, vg}; c_b <= {vb, vb};
        c_hs <= vhs; c_vs <= vvs; c_de <= vde;
    end

    // ------------------------------------------------------------------ the module's picture (VIDEO b0)
    wire [7:0]  video_sel;
    wire [31:0] lf_diag;
    wire        lf_shown;
    generate if (LINUX_FB) begin : g_linuxfb
        linux_fb_x16 linuxfb (
            .bt_clk(bt_clk), .bt_d(bt_d), .clk(clk25),
            .show_linux(video_sel[0]), .cap_rise(video_sel[1]), .cap_uv(video_sel[2]), .diag(lf_diag),
            .in_de(c_de), .in_hs(c_hs), .in_vs(c_vs), .in_r(c_r), .in_g(c_g), .in_b(c_b),
            .out_de(hdmi_de), .out_hs(hdmi_hs), .out_vs(hdmi_vs), .out_r(hdmi_r), .out_g(hdmi_g), .out_b(hdmi_b),
            .linux_locked());
        assign lf_shown = video_sel[0];
    end else begin : g_nolinuxfb                 // VERA's picture straight through; VIDEO ignored
        assign hdmi_de = c_de; assign hdmi_hs = c_hs; assign hdmi_vs = c_vs;
        assign hdmi_r = c_r; assign hdmi_g = c_g; assign hdmi_b = c_b;
        assign lf_diag = 32'd0;
        assign lf_shown = 1'b0;
    end endgenerate

    // ------------------------------------------------------------------ NVRAM shadow (STATUS 72..135)
    reg  [5:0] nv_scan = 6'd0;
    wire [7:0] nv_q;
    reg  [7:0] nv_shadow [0:63];
    always @(posedge clk16) begin
        nv_scan <= nv_scan + 6'd1;
        nv_shadow[nv_scan] <= nv_q;              // x16_rtc's read port is combinational
    end
    wire [511:0] nv_flat;
    generate for (gi = 0; gi < 64; gi = gi + 1) begin : nvf
        assign nv_flat[511 - gi * 8 -: 8] = nv_shadow[gi];
    end endgenerate

    // the output stage: 48 kHz resampler, then the emulator's limiter (x16_audio_out.v; ceiling -1 dBFS)
    wire               limiting;
    x16_audio_out audio(.clk25(clk25), .rst(rst25), .in_strobe(a_strobe), .in_l(a_l), .in_r(a_r),
        .pcm_clken(pcm_clken), .pcm_l(pcm_l), .pcm_r(pcm_r), .pcm_acr(pcm_acr), .limiting(limiting));

    // ------------------------------------------------------------------ SD emulator on VERA's SPI pins
    wire        sd_rd_req, sd_wr_req, sd_rd_ready, sd_rd_error, sd_wr_ack, sd_wr_nak, sd_inited, wbuf_we;
    wire [31:0] sd_lba;
    wire  [7:0] sd_seq, sd_cmd_cnt, sd_last_cmd, rbuf_data, wbuf_data;
    wire  [8:0] rbuf_addr, wbuf_addr;
    sd_emu_x16 sdemu(
        .clk(clk100), .sd_cs_n(sd_cs_n), .sd_sclk(sd_sck), .sd_mosi(sd_mosi), .sd_miso(sd_miso),
        .rd_req(sd_rd_req), .wr_req(sd_wr_req), .req_lba(sd_lba), .req_seq(sd_seq),
        .rd_ready(sd_rd_ready), .rd_error(sd_rd_error), .wr_ack(sd_wr_ack), .wr_nak(sd_wr_nak), .abort(machine_reset),
        .rbuf_addr(rbuf_addr), .rbuf_data(rbuf_data),
        .wbuf_we(wbuf_we), .wbuf_addr(wbuf_addr), .wbuf_data(wbuf_data),
        .inited(sd_inited), .cmd_count(sd_cmd_cnt), .last_cmd(sd_last_cmd));

    // ------------------------------------------------------------------ status bytes (read asynchronously)
    reg        st_poweroff = 1'b0, st_resetreq = 1'b0;     // toggles: m65d sees every event
    always @(posedge clk16) begin
        if (smc_poweroff)  st_poweroff <= !st_poweroff;
        if (smc_reset_req) st_resetreq <= !st_resetreq;
    end
    reg [15:0] vsync_count = 16'd0;
    reg        vs_d = 1'b0;
    always @(posedge clk25) begin
        vs_d <= c_vs;
        if (c_vs && !vs_d) vsync_count <= vsync_count + 16'd1;
    end
    wire [7:0] flags = {cpu_halted, lf_shown, rom_wait, machine_reset, rom_valid, rtc_nv_dirty, st_resetreq, st_poweroff};
`ifdef X16_CONFIG
    always @(posedge clk16) begin
        if (rst16) begin
            cfg_last <= 8'd0; cfg_sel816 <= 1'b0; cfg_speed <= 3'd0;
        end else begin
            if (cfg_we) begin cfg_last <= cfg_byte; cfg_sel816 <= cfg_byte[4]; cfg_speed <= cfg_byte[2:0]; end
            if (machine_reset || smc_reset_req) cfg_speed <= 3'd0;
        end
    end
`ifdef X16_TURBO
    localparam [7:0] CFG_OPT_T = 8'h80;
`else
    localparam [7:0] CFG_OPT_T = 8'h00;
`endif
`ifdef X16_CPU816
    localparam [7:0] CFG_OPT_C = 8'h40;
    wire       st_is816 = cpu_is816;
`else
    localparam [7:0] CFG_OPT_C = 8'h00;
    wire       st_is816 = 1'b0;
`endif
`ifdef X16_TURBO
    wire [2:0] st_speed = speed_now;            // in effect (clkf register; a display value)
`else
    wire [2:0] st_speed = 3'd0;
`endif
    // b3: the speed in effect is a labelled overclock step (build define X16_TURBO_OC = the first such speed value)
`ifdef X16_TURBO_OC
    wire       st_oc = (st_speed >= `X16_TURBO_OC);
`elsif X16_TURBO_OC816
    // the combined 80 MHz build: the 65C816's turbo steps fail static timing there (overclock)
    wire       st_oc = st_is816 && (st_speed != 3'd0);
`else
    wire       st_oc = 1'b0;
`endif
    wire [7:0] cfg_state = CFG_OPT_T | CFG_OPT_C | {3'd0, st_is816, st_oc, st_speed};
    // STATUS 142: the CPU clock in effect in MHz (8, 16, 24, 32, 40), at most the build's maximum (clkf / 2)
`ifdef X16_TURBO_K
    localparam [7:0] MHZ_MAX = 8 * `X16_TURBO_K;
`else
    localparam [7:0] MHZ_MAX = 8'd24;
`endif
    wire [7:0] mhz_req = (st_speed == 3'd0) ? 8'd8 : (st_speed == 3'd1) ? 8'd16 : (st_speed == 3'd2) ? 8'd24 :
                         (st_speed == 3'd3) ? 8'd32 : 8'd40;
    wire [7:0] st_mhz = (mhz_req > MHZ_MAX) ? MHZ_MAX : mhz_req;
`endif

    rk_bridge_x16 bridge(
        .clk(clkbr), .cpuclk(clk100),
        .spi_sck(rk_sck), .spi_cs_n(rk_cs_n), .spi_mosi(rk_mosi), .spi_miso(rk_miso),
        .sd_rd_req(sd_rd_req), .sd_wr_req(sd_wr_req), .sd_lba(sd_lba), .sd_seq(sd_seq),
        .sd_inited(sd_inited), .sd_cmd_cnt(sd_cmd_cnt), .sd_last_cmd(sd_last_cmd),
        .sd_rd_ready(sd_rd_ready), .sd_rd_error(sd_rd_error), .sd_wr_ack(sd_wr_ack), .sd_wr_nak(sd_wr_nak),
        .rbuf_addr(rbuf_addr), .rbuf_data(rbuf_data),
        .wbuf_we(wbuf_we), .wbuf_addr(wbuf_addr), .wbuf_data(wbuf_data),
        .ctrl(ctrl),
        .video_diag({flags, {4'd0, mb_free}, smc_led, mb_frames}),
        .video_diag2({8'h58, 8'h06, vsync_count, 4'd0, rom_bytes, mb_dropped}),
`ifdef X16_CONFIG
        .video_sel(video_sel), .core_stat({nv_flat, lf_diag, cfg_last, cfg_state, st_mhz, 72'd0}), .core_stat2(pk_flat), .caps(LINUX_FB ? 8'h81 : 8'h80),
`else
        .video_sel(video_sel), .core_stat({nv_flat, lf_diag, 96'd0}), .core_stat2(pk_flat), .caps(LINUX_FB ? 8'h81 : 8'h80),
`endif
        .iprog_toggle(iprog_toggle), .iprog_addr(iprog_addr),
        .flash_active(flash_active), .flash_sck(flash_sck), .flash_cs_n(flash_cs_n), .flash_mosi(flash_mosi),
        .flash_miso(flash_miso),
        .core_rx_free(mb_free), .core_rx_we(mb_we), .core_rx_waddr(mb_waddr), .core_rx_wdata(mb_wdata),
        .core_rx_push(mb_push), .core_rx_len(mb_len), .spi_active(bridge_active));
endmodule

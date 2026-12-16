// x16_sys.v - X16-compatible machine around the kdyke 65C02 (x16-k325t, milestone 2).
//
// Clocks: clk16 (16 MHz, CPU side; one 8 MHz CPU cycle = two clk16 periods, phi2 = 0 then 1) and
// clk25 (25 MHz, VERA).  Everything except VERA runs on clk16 with clock enables:
//   cyc_mid  : clk16 edge into PHI2 high (end of the first half of a CPU cycle)
//   cyc_end  : clk16 edge that ends an 8 MHz cycle (PHI2 falls); always 8 MHz, also while the CPU waits
//   cpu_ce   : cyc_end of a cycle the CPU completes (= kdyke 'ready'); low during slow-I/O wait cycles
// Slow I/O ($9F40-$9F5F YM2151, $9FA0-$9FFF IO5-7): the access cycle is stretched by WAIT_SLOW extra
// 8 MHz cycles (3, as the official emulator adds 3 CPU clocks per access).  The device strobe of an
// access covers the whole stretched cycle and every device acts once per access: read side effects
// (VIA flags, VERA DATA0/1 and SPI data) and writes happen only on the completing cycle.
//
// Memory map (the X16 Programmer's Reference, ch. 8): $0000 RAM bank register, $0001 ROM bank
// register (both read back), $0002-$9EFF RAM, $9F00 VIA1, $9F10 VIA2 (parameter), $9F20-$9F3F VERA,
// $9F40-$9F41 YM2151 (A0 decoded, mirrored to $9F5F), other I/O open bus ($9F = address high byte,
// as the emulator), $A000-$BFFF 8 KB window into banked RAM (RAM_BANKS x 8 KB, default 64 = 512 KB;
// the bank number is taken modulo RAM_BANKS, so bank RAM_BANKS reads bank 0 as on the real 512 KB machine,
// whose missing address lines mirror the RAM - the KERNAL counts banks by that wrap-around; HIRAM_OPEN = 1:
// banks >= RAM_BANKS are open bus as in the official emulator - the KERNAL's test then stops at the first
// bank that does not keep a written value, same count), $C000-$FFFF 16 KB window into ROM banks 0-31 (banks >= ROM_BANKS read as zero, banks
// >= 32 are the cartridge space: open bus).
//
// Written for the x16-k325t project, 2026-12-04.  MIT licence (the third-party blocks keep theirs:
// kdyke 65C02 MIT, VERA MIT, IKAOPM BSD-2, VIA 6522 by Gideon Zweijtzer GPL-3.0).
`default_nettype none
// X16_VA: the bus carries a valid-address flag (65C816 internal cycles; the turbo build's 8 MHz bus)
`ifdef X16_CPU816
`define X16_VA
`endif
`ifdef X16_TURBO
`define X16_VA
`endif

module x16_sys #(
    parameter ROM_BANKS   = 32,          // ROM banks backed by memory (16 KB each)
    parameter ROM_HEX     = "",          // simulation: $readmemh image of the ROM (bank 0 first)
    parameter HAVE_VIA2   = 0,           // 1: VIA2 at $9F10 (the official emulator default: none)
    parameter WAIT_SLOW   = 3,           // extra 8 MHz cycles for $9F40-$9F5F and $9FA0-$9FFF
    parameter VERA_BUS    = 1,           // 1: VERA strobe in the first half of the CPU cycle, read data from
                                         //    vera_cpu_port's synchronising sample (no unconstrained crossing);
                                         // 0: strobe in the second half, read data taken combinationally (sim only)
    parameter YM_IRQ      = 1,           // 1: YM2151 IRQ on the CPU IRQ line
    parameter RAM_BANKS   = 64,          // banked RAM: 64 (512 KB), 128 (1 MB) or 256 (2 MB) banks of 8 KB
    parameter HIRAM_OPEN  = 0,           // banks >= RAM_BANKS: 0 = alias modulo RAM_BANKS (missing address lines),
                                         // 1 = the official emulator's rule: reads return open bus (the address
                                         // high byte, $A0-$BF), writes are ignored (memory.c, num_ram_banks)
    parameter MIX_SHIFT   = 3,           // audio gain 2^-MIX_SHIFT (3 = -18.06 dB: the linear mix never clips)
    parameter SMC_VER0    = 8'd47, SMC_VER1 = 8'd0, SMC_VER2 = 8'd0,
    parameter [31:0] YM_PHASE_INC = 32'd960880355   // round(3579545 / 16e6 * 2^32)
) (
    input  wire        clk16,
    input  wire        clk25,
    input  wire        reset_in,          // synchronous to clk16, held >= 64 clk16

    // ROM loading port (the Linux bridge, while the CPU is held in reset)
    input  wire        rom_we,
    input  wire [18:0] rom_addr,
    input  wire  [7:0] rom_data,

    // video (VERA's VGA timing generator; 25 MHz domain)
    output wire  [3:0] vid_r, vid_g, vid_b,
    output wire        vid_hs, vid_vs, vid_de,

    // audio: VERA (PSG + PCM) and YM2151 mixed, clk25 domain, one strobe per VERA sample (48828 Hz)
    output wire signed [15:0] audio_l, audio_r,
    output wire        audio_strobe,

    // SD card on VERA's SPI pins (25 MHz domain)
    output wire        sd_sck, sd_mosi, sd_cs_n,
    input  wire        sd_miso,

    // SMC parallel side (clk16)
    input  wire        kbd_valid,         // one key code (bit 7 = release) per clk16 with valid
    input  wire  [7:0] kbd_code,
    output wire        kbd_full,
    input  wire        mse_valid,
    input  wire  [7:0] mse_byte,
    input  wire        pwr_long_press,
    input  wire        nmi_button,        // level (clk16): one NMI per rising edge (the bridge's RESTORE / NMI button)
    output wire        smc_poweroff,      // pulse: SMC command $01 $00
    output wire        smc_reset_req,     // pulse: SMC $01 $01 or $02 $00 (the system resets)
    output wire        smc_nmi_req,       // pulse: SMC $03 $00 (the NMI is given to the CPU here)
    output wire  [7:0] smc_led,           // SMC $05 (level: $00 off, $FF on)
    // SNES controller ports (clk16, static levels): pad n = port n+1 in bits 12n..12n+11, SNES shift
    // order B Y Select Start Up Down Left Right A X L R, 1 = pressed; snes_present[n] = a pad is on port n+1
    input  wire [47:0] snes_btn,
    input  wire  [3:0] snes_present,
    // RTC parallel side (clk16)
    input  wire        rtc_set,           // load the time below (BCD), oscillator running
    input  wire [55:0] rtc_set_time,      // {year, month, day, wkday, hours, minutes, seconds}
    input  wire  [5:0] rtc_nv_addr,       // NVRAM port for the bridge
    output wire  [7:0] rtc_nv_q,
    output wire        rtc_nv_dirty,
    input  wire        rtc_nv_clear_dirty,
    input  wire        rtc_nv_we,         // preload one SRAM byte (does not set rtc_nv_dirty)
    input  wire  [5:0] rtc_nv_waddr,
    input  wire  [7:0] rtc_nv_wdata,

    // CPU halt and RAM write port (the bridge's "load a PRG and run it"; clk16).  cpu_halt = 1 stops the CPU
    // at its next opcode fetch (RDY low on that cycle, which reads RAM / ROM only, so no I/O access is
    // repeated); cpu_halted = 1 while it is stopped there.  Everything else keeps running (VERA, VIAs and their
    // timers, YM, SMC, RTC); an IRQ / NMI that arrives is taken after the release.  While cpu_halted, ram_we
    // writes one byte per clk16: ram_waddr 0x00000-0x09EFF = low RAM $0000-$9EFF (RAM only: $0000 / $0001
    // are not the bank registers), 0x10000 + bank * 0x2000 + offset = banked RAM (bank modulo RAM_BANKS;
    // HIRAM_OPEN = 1: a bank >= RAM_BANKS is ignored).
    input  wire        cpu_halt,
    output wire        cpu_halted,
    input  wire        ram_we,
    input  wire [20:0] ram_waddr,
    input  wire  [7:0] ram_wdata,

`ifdef X16_CPU816
    // CPU select (build option X16_CPU816): 0 = kdyke 65C02, 1 = P65C816.  Sampled while the machine is in
    // reset (rst), so a change takes effect only at the next machine reset; cpu_is816 = the running CPU.
    input  wire        cpu_sel816,
    output wire        cpu_is816,
`endif
`ifdef X16_TURBO
    // switchable CPU speed (build option X16_TURBO, sys/x16_turbo_core.v): clkf = K x clk16, phase-aligned
    // (K = X16_TURBO_K: 3, 4 or 5 = 48 / 64 / 80 MHz); speed 0 = 8 MHz, 1 = 16, 2 = 24, 3 = 32, 4 = 40 MHz,
    // each limited to clkf / 2 (clk16 register; the board clears it at every machine reset);
    // speed_now = the speed in effect.  The dbg_* outputs are then in the clkf domain.
    input  wire        clkf,
    input  wire  [2:0] speed,
    output wire  [2:0] speed_now,
`endif
    // debug / bench
    output wire        dbg_sync,          // opcode fetch cycle completes this clk16 (with dbg_ce)
    output wire        dbg_ce,
    output wire [15:0] dbg_addr,
    output wire        dbg_we,            // a CPU write completes at this clk16 edge (dbg_addr, dbg_wdata)
    output wire  [7:0] dbg_wdata,
    output wire  [7:0] dbg_ram_bank, dbg_rom_bank,
    output wire        dbg_irq_n
);

    // ------------------------------------------------------------------ reset, cycle timing
    reg [5:0] rst_cnt = 6'd0;
    wire      sys_reset_req;
    reg       rst = 1'b1;
    always @(posedge clk16) begin
        if (reset_in || sys_reset_req) rst_cnt <= 6'd0;
        else if (rst_cnt != 6'd63) rst_cnt <= rst_cnt + 6'd1;
        rst <= (rst_cnt != 6'd63);
    end

    reg phi2 = 1'b0;
    always @(posedge clk16) phi2 <= rst ? 1'b0 : ~phi2;
    wire cyc_mid = !phi2;        // the coming edge goes into PHI2 high
    wire cyc_end =  phi2;        // the coming edge ends the 8 MHz cycle

    // ------------------------------------------------------------------ CPU
    wire [15:0] a;
    wire  [7:0] cpu_do;
    wire        cpu_we;
    wire        cpu_sync;
    wire        cpu_vp;           // vector pull (W65C02S VPB)
    wire [15:0] a_next;           // address of the next CPU cycle (valid before the cycle-end edge)
    wire        cpu_we_next;
    reg   [7:0] cpu_di;
    wire        irq_n, smc_nmi_line, nmi_cpu;
    reg   [2:0] wait_cnt = 3'd0;
    reg         waited = 1'b0;          // this cycle's stretch has been set up
    wire        slow = (a[15:5] == 11'b1001_1111_010) || (a[15:0] >= 16'h9FA0 && a[15:0] <= 16'h9FFF);
`ifdef X16_VA
    wire        cpu_va;           // valid address: always 1 for the 65C02; the 65C816's VDA | VPA; turbo: on the 8 MHz bus
    wire        va_next;
    wire        need_wait = slow && cpu_va && !waited && (WAIT_SLOW != 0);
`else
    wire        need_wait = slow && !waited && (WAIT_SLOW != 0);
`endif
    wire        halt_hold = cpu_halt && cpu_sync;          // stretch the opcode fetch cycle (RDY)
    wire        cpu_ce = cyc_end && (wait_cnt == 3'd0) && !need_wait && !rst && !halt_hold;
`ifndef X16_TURBO
    assign      cpu_halted = halt_hold && !rst;
`endif
    // the access strobe of the current CPU cycle is "final" in its completing 8 MHz cycle
    wire        final_cyc = (wait_cnt == 3'd0) && !need_wait;

    always @(posedge clk16) begin
        if (rst) begin
            wait_cnt <= 3'd0; waited <= 1'b0;
        end else if (cyc_mid && need_wait) begin
            wait_cnt <= WAIT_SLOW[2:0]; waited <= 1'b1;
        end else if (cyc_end) begin
            if (wait_cnt != 3'd0) wait_cnt <= wait_cnt - 3'd1;
            else waited <= 1'b0;                     // the CPU completes this cycle
        end
    end

`ifdef X16_TURBO
    // ---- the CPU side runs on clkf (sys/x16_turbo_core.v); here: its 8 MHz bus
    wire  [7:0] io_q;
    wire        t_halted;
    wire  [7:0] t_ram_bank, t_rom_bank;
`ifdef X16_CPU816
    localparam T_CPU816 = 1;
    wire        t_sel_in = cpu_sel816;
    wire        t_is816;
    assign      cpu_is816 = t_is816;
`else
    localparam T_CPU816 = 0;
    wire        t_sel_in = 1'b0;
    wire        t_is816;
`endif
`ifdef X16_TURBO_CTL
    localparam T_CTL = 1;
`else
    localparam T_CTL = 0;
`endif
`ifdef X16_TURBO_K
    localparam T_K = `X16_TURBO_K;
`else
    localparam T_K = 3;
`endif
    x16_turbo_core #(.K(T_K), .CPU816(T_CPU816), .TURBO_CTL(T_CTL), .ROM_BANKS(ROM_BANKS), .ROM_HEX(ROM_HEX),
                     .RAM_BANKS(RAM_BANKS), .HIRAM_OPEN(HIRAM_OPEN)) tcore(
        .clk16(clk16), .clkf(clkf), .rst(rst), .phi2(phi2), .io_done((wait_cnt == 3'd0) && !need_wait),
        .speed(speed), .sel816_in(t_sel_in), .sel816(t_is816), .irq_n(irq_n), .nmi(nmi_cpu),
        .cpu_halt(cpu_halt), .cpu_halted(t_halted),
        .rom_we(rom_we), .rom_addr(rom_addr), .rom_data(rom_data),
        .ram_we(ram_we), .ram_waddr(ram_waddr), .ram_wdata(ram_wdata),
        .io_q(io_q), .io_a(a), .io_we(cpu_we), .io_do(cpu_do), .io_va(cpu_va),
        .io_a_next(a_next), .io_we_next(cpu_we_next), .io_va_next(va_next), .speed_now(speed_now),
        .dbg_sync(dbg_sync), .dbg_ce(dbg_ce), .dbg_addr(dbg_addr), .dbg_we(dbg_we), .dbg_wdata(dbg_wdata),
        .ram_bank(t_ram_bank), .rom_bank(t_rom_bank));
    assign cpu_sync = 1'b0;               // halt is handled in tcore
    assign cpu_vp   = 1'b0;
    assign cpu_halted = t_halted;
`elsif X16_CPU816
    // ---- two CPUs, one runs (the other is held in reset with its clock enable off; outputs muxed)
    reg sel816 = 1'b0;
    always @(posedge clk16) if (rst) sel816 <= cpu_sel816;
    assign cpu_is816 = sel816;

    wire [15:0] k_a, k_a_next;
    wire  [7:0] k_do;
    wire        k_we, k_we_next, k_sync, k_vp;
    cpu6502 cpu(.clk(clk16), .reset(rst || sel816), .nmi(nmi_cpu), .irq(!irq_n), .ready(cpu_ce && !sel816),
                .write(k_we), .write_next(k_we_next), .sync(k_sync), .address(k_a), .address_next(k_a_next),
                .data_i(cpu_di), .data_o(k_do), .data_o_next(), .cpu_state(), .t(), .cpu_int(),
                .vector_pull(k_vp));

    // The 65C816 (cpu/p65c816) registers everything at its clock edge and drives its bus from registers, so
    // it has no "next address" output.  It is clocked on the FALLING clk16 edge in the middle of the second
    // half of the CPU cycle (CE = cpu_ce: the same completing cycles as the 65C02; nothing cpu_ce depends on
    // changes between that edge and the cycle end).  Its bus outputs for the coming cycle are then valid
    // half a clk16 before the cycle-start edge: they are a_next / cpu_we_next for VERA's port, and registered
    // at the cycle-start edge they are a / cpu_we / cpu_do for everything else, exactly as the 65C02's.
    // It samples its data input at that falling edge, half a clk16 after every source of cpu_di has been
    // registered (memories and VERA's read sample at cyc_mid, VIA / YM data registered every clk16).
    // Bank byte A[23:16] ignored (only bank 0, as on the X16 board).  Device strobes and writes need VDA | VPA:
    // internal cycles (VDA = VPA = 0) touch nothing (the 65C02's dummy cycles are real reads, as before).
    wire        p_clk = ~clk16;
    wire [23:0] p_a_out;
    wire  [7:0] p_d_out;
    wire        p_we_n, p_vda, p_vpa, p_vpb_n;
    reg  [15:0] p_a = 16'd0;
    reg   [7:0] p_do = 8'd0;
    reg         p_we = 1'b0, p_va = 1'b0, p_sync = 1'b0, p_vp = 1'b0;
`ifdef X16_SIM_DBG816
    wire [15:0] p_dbg_a, p_dbg_x, p_dbg_y, p_dbg_d, p_dbg_s, p_dbg_pc;
    wire  [7:0] p_dbg_pbr, p_dbg_dbr;
    wire  [8:0] p_dbg_p;
    wire        p_dbg_int;
`endif
    P65C816 cpu816(.CLK(p_clk), .RST_N(!(rst || !sel816)), .CE(cpu_ce && sel816), .RDY_IN(1'b1),
                   .NMI_N(!nmi_cpu), .IRQ_N(irq_n), .ABORT_N(1'b1), .D_IN(cpu_di), .D_OUT(p_d_out),
                   .A_OUT(p_a_out), .WE(p_we_n), .RDY_OUT(), .VPA(p_vpa), .VDA(p_vda), .MLB(), .VPB(p_vpb_n)
`ifdef X16_SIM_DBG816
                   , .DBG_A(p_dbg_a), .DBG_X(p_dbg_x), .DBG_Y(p_dbg_y), .DBG_D(p_dbg_d), .DBG_S(p_dbg_s),
                   .DBG_PC(p_dbg_pc), .DBG_PBR(p_dbg_pbr), .DBG_DBR(p_dbg_dbr), .DBG_P(p_dbg_p),
                   .DBG_INT(p_dbg_int)
`endif
                   );
    always @(posedge clk16) begin
        p_a <= p_a_out[15:0]; p_do <= p_d_out; p_we <= !p_we_n;
        p_va <= p_vda || p_vpa; p_sync <= p_vda && p_vpa; p_vp <= !p_vpb_n;
    end

    assign a           = sel816 ? p_a : k_a;
    assign a_next      = sel816 ? p_a_out[15:0] : k_a_next;
    assign cpu_we      = sel816 ? p_we : k_we;
    assign cpu_we_next = sel816 ? !p_we_n : k_we_next;
    assign cpu_do      = sel816 ? p_do : k_do;
    assign cpu_sync    = sel816 ? p_sync : k_sync;
    assign cpu_vp      = sel816 ? p_vp : k_vp;
    assign cpu_va      = sel816 ? p_va : 1'b1;
    assign va_next     = sel816 ? (p_vda || p_vpa) : 1'b1;

    assign dbg_sync = cpu_sync;
    assign dbg_ce   = cpu_ce;
    assign dbg_addr = a;
    assign dbg_we   = cpu_we && cpu_ce && cpu_va;
    assign dbg_wdata = cpu_do;
`else
    cpu6502 cpu(.clk(clk16), .reset(rst), .nmi(nmi_cpu), .irq(!irq_n), .ready(cpu_ce),
                .write(cpu_we), .write_next(cpu_we_next), .sync(cpu_sync), .address(a), .address_next(a_next),
                .data_i(cpu_di), .data_o(cpu_do), .data_o_next(), .cpu_state(), .t(), .cpu_int(),
                .vector_pull(cpu_vp));

    assign dbg_sync = cpu_sync;
    assign dbg_ce   = cpu_ce;
    assign dbg_addr = a;
    assign dbg_we   = cpu_we && cpu_ce;
    assign dbg_wdata = cpu_do;
`endif

    // ------------------------------------------------------------------ decode
    wire sel_ram    = a < 16'h9F00;
    wire sel_io     = a[15:8] == 8'h9F;
    wire sel_via1   = sel_io && a[7:4] == 4'h0;
    wire sel_via2   = sel_io && a[7:4] == 4'h1 && HAVE_VIA2;
    wire sel_vera   = sel_io && a[7:5] == 3'b001;
    wire sel_ym     = sel_io && a[7:5] == 3'b010;
    wire sel_hiram  = a[15:13] == 3'b101;
    wire sel_rom    = a[15:14] == 2'b11;
`ifndef X16_TURBO
`ifdef X16_CPU816
    wire wr_now     = cpu_we && cpu_ce && cpu_va;  // a write completes at this edge (65C816: not in internal cycles)
`else
    wire wr_now     = cpu_we && cpu_ce;            // a write completes at this edge
`endif

    // bank registers (also written through to RAM, as the emulator does; reads come from RAM)
    reg [7:0] ram_bank = 8'd0, rom_bank = 8'd0;
    always @(posedge clk16) begin
        if (rst) begin ram_bank <= 8'd0; rom_bank <= 8'd0; end
        else if (wr_now && a == 16'h0000) ram_bank <= cpu_do;
        else if (wr_now && a == 16'h0001) rom_bank <= cpu_do;
        else if (cpu_vp && cpu_ce) rom_bank <= 8'd0;   // VPB clears the ROM bank (emulator: vp6502); $0001 still
                                                     // reads the last value written (it reads the RAM below)
    end
    wire [7:0] rom_bank_eff = cpu_vp ? 8'd0 : rom_bank;
    assign dbg_ram_bank = ram_bank;
    assign dbg_rom_bank = rom_bank;

    // ------------------------------------------------------------------ memories (registered read at cyc_mid)
    // fixed RAM $0000-$9EFF (40,704 bytes; 64 KB array, the I/O and upper part unused)
    (* ram_style = "block" *) reg [7:0] lowram [0:40959];
    reg [7:0] lowram_q;
    // one write port: the CPU, or the bridge's RAM port while the CPU is halted (never both)
    wire        port_we   = ram_we && cpu_halted;
    wire        port_low  = port_we && (ram_waddr < 21'h09F00);
    wire        port_high = port_we && (ram_waddr >= 21'h10000);
    wire [15:0] low_wa    = port_low ? ram_waddr[15:0] : a;
    wire  [7:0] low_wd    = port_low ? ram_wdata : cpu_do;
    always @(posedge clk16) begin
        if (cyc_mid) lowram_q <= lowram[a[15:0] < 16'h9F00 ? a : 16'h0];
        if (port_low || (wr_now && sel_ram)) lowram[low_wa] <= low_wd;
    end
    // banked RAM: RAM_BANKS x 8 KB, bank number modulo RAM_BANKS
    localparam HB = (RAM_BANKS >= 256) ? 8 : (RAM_BANKS >= 128) ? 7 : 6;
    (* ram_style = "block" *) reg [7:0] hiram [0:(1 << (HB + 13)) - 1];
    wire [HB+12:0] hiram_a = {ram_bank[HB-1:0], a[12:0]};
    wire [20:0]    port_hi_off = ram_waddr - 21'h10000;
    wire [HB+12:0] hiram_wa = port_high ? port_hi_off[HB+12:0] : hiram_a;
    wire  [7:0]    hiram_wd = port_high ? ram_wdata : cpu_do;
    reg  [7:0]  hiram_q;
    // fitted: the bank exists (always with HIRAM_OPEN = 0: banks alias modulo RAM_BANKS)
    wire           hiram_fit    = (HIRAM_OPEN == 0) || (ram_bank < RAM_BANKS);
    wire           port_hi_fit  = (HIRAM_OPEN == 0) || (port_hi_off[20:13] < RAM_BANKS);
    always @(posedge clk16) begin
        if (cyc_mid) hiram_q <= hiram[hiram_a];
        if ((port_high && port_hi_fit) || (wr_now && sel_hiram && hiram_fit)) hiram[hiram_wa] <= hiram_wd;
    end
    // ROM: ROM_BANKS x 16 KB, loaded through rom_we (bridge) or ROM_HEX (simulation)
    localparam ROM_AW = (ROM_BANKS > 16) ? 19 : 18;
    (* ram_style = "block" *) reg [7:0] rom [0:ROM_BANKS*16384-1];
    initial if (ROM_HEX != "") $readmemh(ROM_HEX, rom);
    wire [18:0] rom_a = {rom_bank_eff[4:0], a[13:0]};
    reg  [7:0]  rom_q;
    always @(posedge clk16) begin
        if (cyc_mid) rom_q <= (rom_bank_eff < ROM_BANKS) ? rom[rom_a[ROM_AW-1:0]] : 8'h00;
        if (rom_we) rom[rom_addr[ROM_AW-1:0]] <= rom_data;
    end
    integer i;
    initial begin
        for (i = 0; i < 40960; i = i + 1) lowram[i] = 8'h00;   // = the emulator's -zeroram
        for (i = 0; i < (1 << (HB + 13)); i = i + 1) hiram[i] = 8'h00;
    end

`else
    assign dbg_ram_bank = t_ram_bank;
    assign dbg_rom_bank = t_rom_bank;
    integer i;
`endif

    // ------------------------------------------------------------------ VIA1 / VIA2
    wire [7:0] via1_q, via2_q;
    wire       via1_irq, via2_irq;
    wire [7:0] via1_pa_o, via1_pa_t, via1_pb_o, via1_pb_t;
    wire [7:0] via1_pa_i, via1_pb_i;
    // VIA ports: rising = clk16 edge into PHI2 high, falling = end of every 8 MHz cycle (the VIA's
    // PHI2 keeps running while the CPU waits for slow I/O); ren / wen only in the completing cycle.
    iecdrv_via6522 via1(.clock(clk16), .rising(cyc_mid), .falling(cyc_end), .reset(rst),
`ifdef X16_VA
        .addr(a[3:0]), .wen(sel_via1 && cpu_va && cpu_we && final_cyc), .ren(sel_via1 && cpu_va && !cpu_we && final_cyc),
`else
        .addr(a[3:0]), .wen(sel_via1 && cpu_we && final_cyc), .ren(sel_via1 && !cpu_we && final_cyc),
`endif
        .data_in(cpu_do), .data_out(via1_q), .phi2_ref(),
        .port_a_o(via1_pa_o), .port_a_t(via1_pa_t), .port_a_i(via1_pa_i),
        .port_b_o(via1_pb_o), .port_b_t(via1_pb_t), .port_b_i(via1_pb_i),
        .ca1_i(1'b1), .ca2_o(), .ca2_i(1'b1), .ca2_t(), .cb1_o(), .cb1_i(1'b1), .cb1_t(),
        .cb2_o(), .cb2_i(1'b1), .cb2_t(), .irq(via1_irq));
    generate if (HAVE_VIA2) begin : g_via2
        iecdrv_via6522 via2(.clock(clk16), .rising(cyc_mid), .falling(cyc_end), .reset(rst),
`ifdef X16_VA
            .addr(a[3:0]), .wen(sel_via2 && cpu_va && cpu_we && final_cyc), .ren(sel_via2 && cpu_va && !cpu_we && final_cyc),
`else
            .addr(a[3:0]), .wen(sel_via2 && cpu_we && final_cyc), .ren(sel_via2 && !cpu_we && final_cyc),
`endif
            .data_in(cpu_do), .data_out(via2_q), .phi2_ref(),
            .port_a_o(), .port_a_t(), .port_a_i(8'hFF), .port_b_o(), .port_b_t(), .port_b_i(8'hFF),
            .ca1_i(1'b1), .ca2_o(), .ca2_i(1'b1), .ca2_t(), .cb1_o(), .cb1_i(1'b1), .cb1_t(),
            .cb2_o(), .cb2_i(1'b1), .cb2_t(), .irq(via2_irq));
    end else begin : g_novia2
        assign via2_q = 8'h9F; assign via2_irq = 1'b0;
    end endgenerate

    // VIA1 port A: PA0 I2C SDA, PA1 I2C SCL (open drain with pull-ups), PA2 SNES latch, PA3 SNES clock,
    // PA7 / PA6 / PA5 / PA4 = SNES data of ports 1 / 2 / 3 / 4 (no pad: pulled up).  Port B: IEC (PB3 ATN out, PB4 CLK out, PB5 DATA out
    // through inverting open-collector drivers; PB6 CLK in, PB7 DATA in), no IEC device attached.
    wire smc_sda_low, rtc_sda_low;
    wire i2c_sda = !((via1_pa_t[0] && !via1_pa_o[0]) || smc_sda_low || rtc_sda_low);
    wire i2c_scl = !(via1_pa_t[1] && !via1_pa_o[1]);
    wire [7:0] pb_eff = via1_pb_o | ~via1_pb_t;          // undriven pins read high
    wire iec_clk_line  = !(pb_eff[4]);                   // CLK out drives the line low when 1
    wire iec_data_line = !(pb_eff[5]);
    // SNES pads: each a 16-bit parallel-in shift register as the pad's 4021s.  While LATCH is high the
    // register follows the buttons (data line low = pressed) with bits 12-15 high (standard pad ID); every
    // rising CLOCK edge with LATCH low shifts towards bit 0 and fills 0 from the top, so after 16 bits the
    // line reads 0 ("present" for the KERNAL).  An absent pad leaves the line pulled up: 1 on every bit,
    // the KERNAL's "not present" ($FF in its byte 2).
    wire [7:0] pa_eff = via1_pa_o | ~via1_pa_t;
    wire       snes_latch = pa_eff[2], snes_clk = pa_eff[3];
    reg        snes_clk_d = 1'b1;
    reg [15:0] snes_sr [0:3];
    initial for (i = 0; i < 4; i = i + 1) snes_sr[i] = 16'hFFFF;
    integer n;
    always @(posedge clk16) begin
        snes_clk_d <= snes_clk;
        for (n = 0; n < 4; n = n + 1)
            if (snes_latch) snes_sr[n] <= {4'b1111, ~snes_btn[12*n +: 12]};
            else if (snes_clk && !snes_clk_d) snes_sr[n] <= {1'b0, snes_sr[n][15:1]};
    end
    wire [3:0] snes_data;
    genvar gp;
    generate for (gp = 0; gp < 4; gp = gp + 1) begin : g_snes
        assign snes_data[gp] = snes_present[gp] ? snes_sr[gp][0] : 1'b1;
    end endgenerate
    assign via1_pa_i = {snes_data[0], snes_data[1], snes_data[2], snes_data[3], 1'b1, 1'b1, i2c_scl, i2c_sda};
    assign via1_pb_i = {iec_data_line, iec_clk_line, 6'b111111};

    // ------------------------------------------------------------------ I2C: SMC ($42) and RTC ($6F)
    x16_smc #(.VER0(SMC_VER0), .VER1(SMC_VER1), .VER2(SMC_VER2)) smc(
        .clk(clk16), .rst(1'b0), .bus_rst(rst), .scl(i2c_scl), .sda(i2c_sda), .sda_low(smc_sda_low),
        .kbd_valid(kbd_valid), .kbd_code(kbd_code), .kbd_full(kbd_full),
        .mse_valid(mse_valid), .mse_byte(mse_byte), .pwr_long_press(pwr_long_press),
        .poweroff(smc_poweroff), .reset_req(smc_reset_req), .nmi(smc_nmi_line), .nmi_evt(smc_nmi_req), .led(smc_led));
    x16_rtc rtc(.clk(clk16), .rst(rst), .scl(i2c_scl), .sda(i2c_sda), .sda_low(rtc_sda_low),
        .set(rtc_set), .set_time(rtc_set_time), .nv_addr(rtc_nv_addr), .nv_q(rtc_nv_q),
        .nv_dirty(rtc_nv_dirty), .nv_clear_dirty(rtc_nv_clear_dirty),
        .nv_we(rtc_nv_we), .nv_waddr(rtc_nv_waddr), .nv_wdata(rtc_nv_wdata));
    // NMI button: each rising edge drives the CPU's NMI line for 32 clk16 (16 CPU cycles, as the SMC model's
    // NMI pulse), ORed with the SMC's; the CPU's NMI is edge triggered, so a held button gives one NMI
    reg        nmib_d = 1'b0;
    reg  [5:0] nmib_cnt = 6'd0;
    always @(posedge clk16) begin
        nmib_d <= nmi_button;
        if (nmi_button && !nmib_d) nmib_cnt <= 6'd32;
        else if (nmib_cnt != 6'd0) nmib_cnt <= nmib_cnt - 6'd1;
    end
    assign nmi_cpu = smc_nmi_line || (nmib_cnt != 6'd0);
    // SMC reset request: the machine resets (CPU, banks, VIAs, YM; the ROM and RAM contents stay), as the real
    // SMC pulls the CPU's reset line; the SMC (its own MCU), the RTC and VERA keep running
    assign sys_reset_req = smc_reset_req;

    // ------------------------------------------------------------------ VERA
    wire [7:0] vera_q;
    wire       vera_irq_n;
    wire signed [16:0] vera_a17_l, vera_a17_r;
    // VERA_BUS = 1: the port's PHI2 window is the CPU cycle's FIRST half.  At the cycle-start edge the port
    // captures cs / we / address of the coming cycle (the CPU's *_next outputs, valid before that edge);
    // during the first half the live address is the current one; write data (the CPU's DOR, registered at
    // the cycle start) is captured at the middle edge together with the read sample, which the CPU then
    // uses at the cycle end, one clk16 later: clk25 -> clk16 only through the port's ASYNC_REG sample, as
    // in milestone 1.  VERA is never a slow-I/O address, so its access cycle always completes.
`ifdef X16_VA
    wire        vsel_next = (a_next[15:5] == 11'b1001_1111_001) && va_next && !rst;
`else
    wire        vsel_next = (a_next[15:5] == 11'b1001_1111_001) && !rst;
`endif
    wire        v_cs  = VERA_BUS ? (phi2 ? vsel_next   : sel_vera) : (sel_vera && final_cyc);
    wire        v_we  = VERA_BUS ? (phi2 ? cpu_we_next : cpu_we)   : cpu_we;
    wire [4:0]  v_a   = VERA_BUS ? (phi2 ? a_next[4:0] : a[4:0])   : a[4:0];
    x16_vera_adapter #(.SAMPLED(VERA_BUS)) vera(
        .clk16(clk16), .phi2(VERA_BUS ? !phi2 : phi2), .cs(v_cs), .we(v_we), .a(v_a), .d(cpu_do),
        .q(vera_q), .clk25(clk25), .reset(rst), .irq_n(vera_irq_n),   // rst: every machine reset (t3f)
        .vid_r(vid_r), .vid_g(vid_g), .vid_b(vid_b), .vid_hs(vid_hs), .vid_vs(vid_vs), .vid_de(vid_de),
        .sd_sck(sd_sck), .sd_mosi(sd_mosi), .sd_miso(sd_miso), .sd_cs_n(sd_cs_n),
        .audio17_l(vera_a17_l), .audio17_r(vera_a17_r), .audio_strobe(audio_strobe));
    reg [1:0] vera_irq_sync = 2'b11;
    always @(posedge clk16) vera_irq_sync <= {vera_irq_sync[0], vera_irq_n};

    // ------------------------------------------------------------------ YM2151
    wire [7:0] ym_q;
    wire       ym_irq_n;
    wire signed [15:0] ym_l, ym_r;
    wire        ym_tgl;
    x16_ym #(.PHASE_INC(YM_PHASE_INC)) ym(
`ifdef X16_VA
        .clk(clk16), .rst(rst), .cs(sel_ym && cpu_va), .final_cyc(final_cyc), .cyc_end(cyc_end),
`else
        .clk(clk16), .rst(rst), .cs(sel_ym), .final_cyc(final_cyc), .cyc_end(cyc_end),
`endif
        .we(cpu_we), .a0(a[0]), .d(cpu_do), .q(ym_q), .irq_n(ym_irq_n), .left(ym_l), .right(ym_r),
        .sample_toggle(ym_tgl));

    // ------------------------------------------------------------------ audio mix (clk25)
    x16_audio_mix #(.MIX_SHIFT(MIX_SHIFT)) mix(.clk25(clk25), .vera_l(vera_a17_l), .vera_r(vera_a17_r), .vera_strobe(audio_strobe),
        .ym_l(ym_l), .ym_r(ym_r), .ym_toggle(ym_tgl), .out_l(audio_l), .out_r(audio_r), .clip());

    // ------------------------------------------------------------------ interrupts
    assign irq_n = !(via1_irq || (HAVE_VIA2 && via2_irq) || !vera_irq_sync[1] || (YM_IRQ && !ym_irq_n));
    assign dbg_irq_n = irq_n;

    // ------------------------------------------------------------------ read data
    // memory data from the cyc_mid registers; VIA data registered by the VIA every clk16 from the
    // live address; VERA read data is sampled by the CPU at the end of the cycle (see the adapter).
`ifdef X16_TURBO
    // turbo: the I/O part only (memories are in tcore), from the 8 MHz bus
    reg [7:0] io_qr;
    assign io_q = io_qr;
    always @* begin
        if (sel_via1)           io_qr = via1_q;
        else if (sel_via2)      io_qr = via2_q;
        else if (sel_vera)      io_qr = vera_q;
        else if (sel_ym)        io_qr = ym_q;
        else                    io_qr = 8'h9F;              // open bus
    end
`else
    always @* begin
        if (a == 16'h0000)      cpu_di = lowram_q;          // = last value written ($0000/$0001 write through)
        else if (sel_ram)       cpu_di = lowram_q;
        else if (sel_via1)      cpu_di = via1_q;
        else if (sel_via2)      cpu_di = via2_q;
        else if (sel_vera)      cpu_di = vera_q;
        else if (sel_ym)        cpu_di = ym_q;
        else if (sel_io)        cpu_di = 8'h9F;             // open bus
        else if (sel_hiram)     cpu_di = hiram_fit ? hiram_q : a[15:8];   // unfitted bank: open bus
        else if (rom_bank_eff < 8'd32) cpu_di = rom_q;
        else                    cpu_di = a[15:8];           // cartridge space: open bus
    end
`endif
`ifdef X16_SIM_STROBES
    // simulation only: one pulse per device access as the device takes it (VIA1 at the cycle end of its
    // completing cycle; YM write at the end of the stretched access)
    wire sim_via_strobe = sel_via1 && cpu_va && final_cyc && cyc_end;
    wire sim_ym_strobe  = sel_ym && cpu_va && cpu_we && final_cyc && cyc_end;
`endif
endmodule

`default_nettype wire

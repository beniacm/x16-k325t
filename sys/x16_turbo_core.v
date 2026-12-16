// x16_turbo_core.v - the CPU side of x16_sys for builds with the switchable CPU speed (build option
// X16_TURBO; x16-k325t, written 2026-12-16).  It holds the CPU (kdyke 65C02, and with CPU816 = 1 also
// P65C816 and the select), the memories (ROM, low RAM, banked RAM), the bank registers and the CPU's read mux.
// Everything that must keep the real machine's timing stays in x16_sys on clk16 (VIAs, VERA's port, YM,
// SMC / RTC, the slow-I/O stretch): it sees "the 8 MHz bus" driven from here.
//
// Clocks: clkf = K x clk16 (48 MHz for K = 3, 64 MHz for K = 4), both from one MMCM with integer dividers, so every K-th clkf
// edge is a clk16 edge.  pos counts clkf edges since the last clk16 edge (from a toggle of clk16 sampled in
// clkf); at16 = "the coming clkf edge is a clk16 edge", e0n = it is a cyc_end edge (an 8 MHz cycle starts),
// e0m1n = it is the clkf edge before a cyc_end edge.
//
// The 8 MHz bus (io_a / io_we / io_do / io_va): clkf registers that change only at clk16 edges, so to clk16
// logic they are clk16 registers.  io_*_next = their value after the coming edge (VERA's port captures the
// coming cycle at the cyc_end edge, as with the 65C02's address_next in x16_sys).  io_done (from x16_sys,
// clk16 side) = the access on the bus completes at the coming cyc_end edge (no slow-I/O wait left).
//
// Speed 0 (8 MHz; after configuration and every reset) = the design without this option, cycle for cycle:
//   every CPU cycle is put on the 8 MHz bus, the CPU completes a cycle at a cyc_end edge where io_done (the
//   65C816 one clkf edge earlier, as its falling-edge clock in the non-turbo design: it needs its next
//   address before the cyc_end edge), memories are read and written as before (only the clock is finer).
// Speed 1 / 2 / 3 (16 / 24 / clkf/2 MHz): a memory cycle takes N clkf edges (K / 2 or 3,3,2 / 2): the memories are read
//   at every clkf edge, the CPU completes after N edges.  An I/O cycle ($9F00-$9FFF with a valid address)
//   waits for the next 8 MHz cycle start, is put on the 8 MHz bus for that cycle (VERA / VIA / YM see exactly
//   the access of the 8 MHz machine: same strobes, same stretch in time for slow I/O) and completes at its
//   end.  So time-based parts never speed up and every device access happens once.
// Speed changes take effect at a CPU cycle boundary that is aligned as speed 0 needs it: 8 -> fast at the
// next completed cycle, fast -> 8 by stretching the next memory cycle to the 8 MHz grid.
// TURBO_CTL = 1 (simulation control only, never built): I/O cycles in fast mode are NOT aligned to the 8 MHz
//   grid: they complete after N clkf edges like memory cycles and are on the bus only for that time.
`default_nettype none

module x16_turbo_core #(
    parameter K          = 3,
    parameter CPU816     = 0,
    parameter TURBO_CTL  = 0,
    parameter ROM_BANKS  = 32,
    parameter ROM_HEX    = "",
    parameter RAM_BANKS  = 64,
    parameter HIRAM_OPEN = 0
) (
    input  wire        clk16,
    input  wire        clkf,
    input  wire        rst,           // clk16 register
    input  wire        phi2,          // clk16 register (0 = first half of the 8 MHz cycle)
    input  wire        io_done,       // clk16 side: the bus access completes at the coming cyc_end edge
    input  wire  [2:0] speed,         // clk16 register (board): 0 = 8 MHz, 1 = 16, 2 = 24, 3 = 32 (K >= 4), 4 = 40 (K = 5)
    input  wire        sel816_in,     // CPU select, taken while rst
    output reg         sel816 = 1'b0,
    input  wire        irq_n,
    input  wire        nmi,
    input  wire        cpu_halt,
    output wire        cpu_halted,
    input  wire        rom_we,        // clk16 (bridge)
    input  wire [18:0] rom_addr,
    input  wire  [7:0] rom_data,
    input  wire        ram_we,        // clk16 (bridge, while halted)
    input  wire [20:0] ram_waddr,
    input  wire  [7:0] ram_wdata,
    input  wire  [7:0] io_q,          // read data of the access on the 8 MHz bus (clk16 side)
    output reg  [15:0] io_a = 16'd0,
    output reg         io_we = 1'b0,
    output reg   [7:0] io_do = 8'd0,
    output reg         io_va = 1'b0,
    output wire [15:0] io_a_next,
    output wire        io_we_next,
    output wire        io_va_next,
    output reg   [2:0] speed_now = 3'd0,   // the speed in effect (clkf)
    // debug / bench (clkf domain)
    output wire        dbg_sync, dbg_ce,
    output wire [15:0] dbg_addr,
    output wire        dbg_we,
    output wire  [7:0] dbg_wdata,
    output reg   [7:0] ram_bank = 8'd0,
    output reg   [7:0] rom_bank = 8'd0
);
    // ------------------------------------------------------------------ clk16 phase in clkf
    reg  tog16 = 1'b0;
    always @(posedge clk16) tog16 <= !tog16;
    reg  tog_f = 1'b0;
    reg  [2:0] pos = 3'd0;
    localparam [2:0] KM1 = K - 1;
    wire chg = tog16 != tog_f;                     // true in the first clkf period after a clk16 edge
    wire [2:0] pos_next = chg ? 3'd1 : (pos == KM1) ? 3'd0 : pos + 3'd1;   // clkf edges since a clk16 edge, after the coming edge
    always @(posedge clkf) begin
        tog_f <= tog16;
        pos <= pos_next;
    end
    wire at16  = (pos_next == 3'd0);               // the coming clkf edge is a clk16 edge
    wire e0n   = at16 && phi2;                     // ... and ends an 8 MHz cycle (x16_sys cyc_end)
    wire e0m1n = phi2 && (pos_next == KM1);        // the clkf edge before a cyc_end edge (second half: phi2 = 1)

    // ------------------------------------------------------------------ CPUs
    wire        mode8;                             // speed 0 in effect
    wire        ce;                                // the running CPU completes a cycle at the coming clkf edge
    wire [15:0] k_a, k_a_next;
    wire  [7:0] k_do, k_do_next;
    wire        k_we, k_we_next, k_sync, k_vp;
    reg   [7:0] cpu_di;
    wire        p816 = (CPU816 != 0) && sel816;
    always @(posedge clk16) if (rst) sel816 <= (CPU816 != 0) && sel816_in;
    cpu6502 cpu(.clk(clkf), .reset(rst || p816), .nmi(nmi), .irq(!irq_n), .ready(ce && !p816),
                .write(k_we), .write_next(k_we_next), .sync(k_sync), .address(k_a), .address_next(k_a_next),
                .data_i(cpu_di), .data_o(k_do), .data_o_next(k_do_next), .cpu_state(), .t(), .cpu_int(),
                .vector_pull(k_vp));
    wire [23:0] p_a_out;
    wire  [7:0] p_d_out;
    wire        p_we_n, p_vda, p_vpa, p_vpb_n;
    generate if (CPU816) begin : g816
        P65C816 cpu816(.CLK(clkf), .RST_N(!(rst || !sel816)), .CE(ce && sel816), .RDY_IN(1'b1),
                       .NMI_N(!nmi), .IRQ_N(irq_n), .ABORT_N(1'b1), .D_IN(cpu_di), .D_OUT(p_d_out),
                       .A_OUT(p_a_out), .WE(p_we_n), .RDY_OUT(), .VPA(p_vpa), .VDA(p_vda), .MLB(), .VPB(p_vpb_n)
`ifdef X16_SIM_DBG816
                       , .DBG_A(), .DBG_X(), .DBG_Y(), .DBG_D(), .DBG_S(), .DBG_PC(), .DBG_PBR(), .DBG_DBR(), .DBG_P(),
                       .DBG_INT()
`endif
                       );
    end else begin : gno816
        assign p_a_out = 24'd0; assign p_d_out = 8'd0; assign p_we_n = 1'b1;
        assign p_vda = 1'b0; assign p_vpa = 1'b0; assign p_vpb_n = 1'b1;
    end endgenerate

    // the running CPU's current cycle (address etc. valid since its last completed cycle)
    wire [15:0] c_a    = p816 ? p_a_out[15:0] : k_a;
    wire        c_we   = p816 ? !p_we_n : k_we;
    wire  [7:0] c_do   = p816 ? p_d_out : k_do;
    wire        c_va   = p816 ? (p_vda || p_vpa) : 1'b1;
    wire        c_sync = p816 ? (p_vda && p_vpa) : k_sync;
    wire        c_vp   = p816 ? !p_vpb_n : k_vp;
    wire        c_io   = c_va && (c_a[15:8] == 8'h9F);
    // "after the coming edge": the 65C02 changes its outputs at the edge where it completes (address_next);
    // the 65C816 changed them at its completing edge already (c_known = 0: not known before that edge)
    wire        kce = ce && !p816;
    wire [15:0] n_a   = kce ? k_a_next  : c_a;
    wire        n_we  = kce ? k_we_next : c_we;
    wire  [7:0] n_do  = kce ? k_do_next : c_do;
    wire        n_va  = kce ? 1'b1      : c_va;
    wire        n_io  = n_va && (n_a[15:8] == 8'h9F);
    wire        n_known = !(ce && p816);

    // ------------------------------------------------------------------ mode, cycle engine
    reg   [2:0] tm = 3'd0;                         // speed in effect: 0 = 8 MHz
    assign      mode8 = (tm == 3'd0);
    // clkf edges per memory cycle in fast mode (clkf = 16 x K MHz; patterns give the average):
    //   speed 1 = 16 MHz: K edges
    //   speed 2 = 24 MHz: K = 3: 2;  K = 4: 3, 3, 2;  K = 5: 3, 3, 4
    //   speed 3 = 32 MHz: K = 4: 2;  K = 5: 3, 2;     K = 3: 2 (24 MHz, the maximum there)
    //   speed 4 = 40 MHz: K = 5: 2;  otherwise as speed 3
    localparam [2:0] K3 = K;
    reg   [1:0] seq = 2'd0;
    reg         alt = 1'b0;
    wire  [2:0] N = (tm == 3'd1) ? K3 :
                    (tm == 3'd2) ? ((K == 4) ? ((seq == 2'd2) ? 3'd2 : 3'd3) : (K == 5) ? ((seq == 2'd2) ? 3'd4 : 3'd3) : 3'd2) :
                    (tm == 3'd3) ? ((K == 5) ? (alt ? 3'd2 : 3'd3) : 3'd2) : 3'd2;
    reg   [2:0] cnt = 3'd0;                        // clkf edges since the last completed cycle (saturating)
    reg         pres = 1'b0;                       // the current CPU cycle is on the 8 MHz bus
    // the halt (RDY at an opcode fetch) sees the 65C816's fetch flag as the non-turbo design does at 8 MHz:
    // registered at clk16 edges (its outputs change one clkf edge before the cycle start)
    reg         sync816_r = 1'b0;
    always @(posedge clkf) if (at16) sync816_r <= p_vda && p_vpa;
    wire        h_sync = (p816 && mode8) ? sync816_r : c_sync;
    wire        halt_hold = cpu_halt && h_sync;
    assign      cpu_halted = halt_hold && !rst;
    wire        ce8_edge = p816 ? e0m1n : e0n;     // where a cycle completes at 8 MHz
    wire        want8 = (speed == 3'd0);
    // completing the current cycle at the coming edge
    wire        io_cyc = c_io && (TURBO_CTL == 0);
    wire        ce_mode8 = ce8_edge && io_done && pres;
    wire        ce_io    = ce8_edge && io_done && pres;          // fast mode, an I/O cycle on the bus
    wire        ce_mem   = want8 ? (ce8_edge && cnt >= N - 3'd1 && (!pres || io_done))   // aligning back to 8 MHz
                                 : (cnt >= N - 3'd1 && (!pres || TURBO_CTL != 0));
    assign ce = !rst && !halt_hold && (mode8 ? ce_mode8 : (io_cyc ? ce_io : ce_mem));
    always @(posedge clkf) begin
        if (rst) begin
            tm <= 3'd0; cnt <= 3'd0;
        end else begin
            cnt <= ce ? 3'd0 : (cnt == 3'd7) ? cnt : cnt + 3'd1;
            if (ce) begin seq <= (seq == 2'd2) ? 2'd0 : seq + 2'd1; alt <= !alt; end
            if (ce) tm <= speed;                   // mode changes only at completed cycles on the 8 MHz grid
        end                                        // (fast -> 8 completes on the grid: ce_mem / ce_io)
    end
    always @(posedge clkf) speed_now <= tm;

    // ------------------------------------------------------------------ the 8 MHz bus
    // mode after the coming edge (a completed cycle may switch it)
    wire        tm8_after = ce ? want8 : mode8;
    wire        bus_free = !io_va || io_done;      // the access on the bus (if any) ends at the coming cyc_end
    // fast mode: put the CPU's (next) cycle on the bus at a cyc_end edge if it is an I/O cycle
    wire        present_fast = n_known && n_io && !(pres && !ce);
    wire        load8 = at16 && tm8_after;         // 8 MHz: the bus follows the CPU at every clk16 edge
    wire        loadf = e0n && !tm8_after && bus_free;
    assign io_a_next  = (load8 || (loadf && present_fast)) ? n_a  : io_a;
    assign io_we_next = (load8 || (loadf && present_fast)) ? n_we : io_we;
    assign io_va_next = load8 ? (n_known ? n_va : io_va) : loadf ? present_fast : io_va;
    always @(posedge clkf) begin
        if (load8) begin
            if (n_known) begin io_a <= n_a; io_we <= n_we; io_do <= n_do; io_va <= n_va; end
        end else if (loadf) begin
            io_va <= present_fast;
            if (present_fast) begin io_a <= n_a; io_we <= n_we; io_do <= n_do; end
        end
        // pres: the CPU cycle after the coming edge is (still) on the bus
        if (rst) pres <= 1'b0;
        else if (load8) pres <= 1'b1;
        else if (loadf && present_fast) pres <= 1'b1;
        else if (ce) pres <= 1'b0;
        else if (e0n && TURBO_CTL == 0 && pres && io_done) pres <= 1'b0;
    end

    // ------------------------------------------------------------------ memories, bank registers
    wire sel_ram   = c_a < 16'h9F00;
    wire sel_hiram = c_a[15:13] == 3'b101;
    wire wr_mem    = c_we && ce && c_va && !c_io;
    always @(posedge clkf) begin
        if (rst) begin ram_bank <= 8'd0; rom_bank <= 8'd0; end
        else if (wr_mem && c_a == 16'h0000) ram_bank <= c_do;
        else if (wr_mem && c_a == 16'h0001) rom_bank <= c_do;
        else if (c_vp && ce) rom_bank <= 8'd0;
    end
    wire [7:0] rom_bank_eff = c_vp ? 8'd0 : rom_bank;
    // bridge ports (clk16 pulses): taken once, at the clkf edge that is a clk16 edge
    // low RAM
    (* ram_style = "block" *) reg [7:0] lowram [0:40959];
    reg [7:0] lowram_q;
    wire        port_we   = ram_we && cpu_halted && at16;
    wire        port_low  = port_we && (ram_waddr < 21'h09F00);
    wire        port_high = port_we && (ram_waddr >= 21'h10000);
    wire [15:0] low_wa    = port_low ? ram_waddr[15:0] : c_a;
    wire  [7:0] low_wd    = port_low ? ram_wdata : c_do;
    always @(posedge clkf) begin
        lowram_q <= lowram[c_a < 16'h9F00 ? c_a : 16'h0];
        if (port_low || (wr_mem && sel_ram)) lowram[low_wa] <= low_wd;
    end
    localparam HB = (RAM_BANKS >= 256) ? 8 : (RAM_BANKS >= 128) ? 7 : 6;
    (* ram_style = "block" *) reg [7:0] hiram [0:(1 << (HB + 13)) - 1];
    wire [HB+12:0] hiram_a = {ram_bank[HB-1:0], c_a[12:0]};
    wire [20:0]    port_hi_off = ram_waddr - 21'h10000;
    wire [HB+12:0] hiram_wa = port_high ? port_hi_off[HB+12:0] : hiram_a;
    wire  [7:0]    hiram_wd = port_high ? ram_wdata : c_do;
    reg  [7:0]  hiram_q;
    wire           hiram_fit    = (HIRAM_OPEN == 0) || (ram_bank < RAM_BANKS);
    wire           port_hi_fit  = (HIRAM_OPEN == 0) || (port_hi_off[20:13] < RAM_BANKS);
    always @(posedge clkf) begin
        hiram_q <= hiram[hiram_a];
        if ((port_high && port_hi_fit) || (wr_mem && sel_hiram && hiram_fit)) hiram[hiram_wa] <= hiram_wd;
    end
    localparam ROM_AW = (ROM_BANKS > 16) ? 19 : 18;
    (* ram_style = "block" *) reg [7:0] rom [0:ROM_BANKS*16384-1];
    initial if (ROM_HEX != "") $readmemh(ROM_HEX, rom);
    wire [18:0] rom_a = {rom_bank_eff[4:0], c_a[13:0]};
    reg  [7:0]  rom_q;
    // the bridge's ROM writes, registered once per clk16 period (a single write enable for the memory)
    reg         rom_we_f = 1'b0;
    reg  [18:0] rom_addr_f = 19'd0;
    reg   [7:0] rom_data_f = 8'd0;
    always @(posedge clkf) begin
        rom_we_f <= rom_we && at16; rom_addr_f <= rom_addr; rom_data_f <= rom_data;
    end
    always @(posedge clkf) begin
        rom_q <= (rom_bank_eff < ROM_BANKS) ? rom[rom_a[ROM_AW-1:0]] : 8'h00;
        if (rom_we_f) rom[rom_addr_f[ROM_AW-1:0]] <= rom_data_f;
    end
    integer i;
    initial begin
        for (i = 0; i < 40960; i = i + 1) lowram[i] = 8'h00;
        for (i = 0; i < (1 << (HB + 13)); i = i + 1) hiram[i] = 8'h00;
    end
    always @* begin
        if (c_a == 16'h0000)        cpu_di = lowram_q;
        else if (sel_ram)           cpu_di = lowram_q;
        else if (c_a[15:8] == 8'h9F) cpu_di = io_q;
        else if (sel_hiram)         cpu_di = hiram_fit ? hiram_q : c_a[15:8];
        else if (rom_bank_eff < 8'd32) cpu_di = rom_q;
        else                        cpu_di = c_a[15:8];
    end

    assign dbg_sync  = c_sync;
    assign dbg_ce    = ce;
    assign dbg_addr  = c_a;
    assign dbg_we    = c_we && ce && c_va;
    assign dbg_wdata = c_do;
endmodule

`default_nettype wire

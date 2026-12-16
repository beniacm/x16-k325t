//`default_nettype none
// x16_mailbox.v (x16-k325t) -- frames from the Linux module into the X16 machine.
//
// rk_bridge command 0x90 CORE_PUT writes a frame (<= 2047 bytes) into one of two 2 KB slots of a
// dual-clock block RAM (clkbr side: we / waddr / wdata, push + len at the end of the frame) and
// may do so only while core_rx_free != 0.  The clk16 side parses a full slot byte by byte and
// frees it.  Slot state crosses as toggles (two flip-flops each way); a slot's bytes and length
// are stable while it is full.
//
// Frame = sub-command byte + payload (doc/bridge-x16.md, section "x16-k325t board top"):
//   01 ROM_WRITE  addr[18:16] addr[15:8] addr[7:0] data...  -> rom_we/rom_addr/rom_data, one byte
//                 per clk16, accepted only while the machine is held in reset (else counted as
//                 dropped).  A frame starting at address 0 starts a new load: rom_bytes restarts at
//                 0 and rom_valid drops; rom_valid rises when rom_bytes reaches 256 KB.  Neither is
//                 touched by a machine reset (top 3: until then every reset cleared the count, so the
//                 status showed no ROM after m65ctl reset although the ROM was still there)
//   02 KEYS       code...   -> the SMC key queue (IBM key numbers, bit 7 = release); waits while
//                 the queue is full (the slot stays occupied: the module sees fewer free slots)
//   03 MOUSE      byte...   -> the SMC mouse queue (PS/2 packets)
//   04 RTC_SET    sec min hour wkday date month year (BCD, MCP7940N order) -> rtc_set
//   05 PADS       present mask, then 4 x 2 bytes little endian (bits 0..11 SNES order: B Y Select
//                 Start Up Down Left Right A X L R, 1 = pressed) -> snes_present / snes_btn (levels)
//   06 NV_WRITE   first address, then bytes -> nv_we / nv_waddr / nv_wdata, one per clk16
//   07 NV_CLEAR   -> nv_clear pulse (the NVRAM dirty flag)
//   08 RAM_WRITE  addr[23:16] addr[15:8] addr[7:0] data... -> ram_we/ram_waddr/ram_wdata, one byte per
//                 clk16 (x16_sys takes them only while the CPU is halted: 0x00000-0x09EFF low RAM,
//                 0x10000 + bank * 0x2000 + offset banked RAM)
//   09 HALT       one byte: bit 0 = cpu_halt level (the CPU stops at its next opcode fetch)
//   0A PEEK       addr[15:8] addr[7:0] -> peek_req pulse with peek_addr: x16_board copies 64 bytes of
//                 its low-RAM shadow from there into STATUS 156..219 (interface version 5)
//   0B CONFIG     one byte (only in builds with X16_CPU816 or X16_TURBO, define X16_CONFIG): cfg_we pulse with
//                 cfg_byte; x16_board takes b1:0 = CPU speed, b4 = CPU select (see x16_board.v); other builds
//                 count it as unknown
//   other         ignored (counted)
module x16_mailbox (
    // bridge side
    input  wire        clkbr,
    input  wire        rx_we,
    input  wire [10:0] rx_waddr,
    input  wire  [7:0] rx_wdata,
    input  wire        rx_push,
    input  wire [10:0] rx_len,
    output reg   [3:0] rx_free = 4'd2,

    // machine side (clk16)
    input  wire        clk16,
    input  wire        machine_in_reset,
    output reg         rom_we = 1'b0,
    output reg  [18:0] rom_addr = 19'd0,
    output reg   [7:0] rom_data = 8'd0,
    output reg  [19:0] rom_bytes = 20'd0,
    output reg         rom_valid = 1'b0,          // a whole ROM (256 KB) since the last load started
    output reg         kbd_valid = 1'b0,
    output reg   [7:0] kbd_code = 8'd0,
    input  wire        kbd_full,
    output reg         mse_valid = 1'b0,
    output reg   [7:0] mse_byte = 8'd0,
    output reg         rtc_set = 1'b0,
    output reg  [55:0] rtc_set_time = 56'd0,      // {year, month, date, wkday, hours, minutes, seconds}
    output reg  [47:0] snes_btn = 48'd0,
    output reg   [3:0] snes_present = 4'd0,
    output reg         nv_we = 1'b0,
    output reg   [5:0] nv_waddr = 6'd0,
    output reg   [7:0] nv_wdata = 8'd0,
    output reg         nv_clear = 1'b0,
    output reg         ram_we = 1'b0,
    output reg  [20:0] ram_waddr = 21'd0,
    output reg   [7:0] ram_wdata = 8'd0,
    output reg         cpu_halt = 1'b0,
    output reg         peek_req = 1'b0,
    output reg  [15:0] peek_addr = 16'd0,
`ifdef X16_CONFIG
    output reg         cfg_we = 1'b0,
    output reg   [7:0] cfg_byte = 8'd0,
`endif
    output reg   [7:0] frames = 8'd0,             // frames parsed (wraps)
    output reg   [7:0] dropped = 8'd0);           // ROM bytes outside reset, unknown sub-commands (wraps)

    // ---- slot RAM: 2 x 2048 bytes, written in clkbr, read in clk16
    (* ram_style = "block" *) reg [7:0] mem [0:4095];
    reg        wslot = 1'b0;
    always @(posedge clkbr) if (rx_we) mem[{wslot, rx_waddr}] <= rx_wdata;

    // ---- slot state: full_tgl[s] toggles in clkbr when slot s is pushed, free_tgl[s] in clk16 when parsed
    reg  [1:0] full_tgl = 2'b00;
    reg [10:0] len0 = 11'd0, len1 = 11'd0;
    reg  [1:0] free_tgl = 2'b00;
    (* ASYNC_REG = "TRUE" *) reg [1:0] free_s1 = 2'b00, free_s2 = 2'b00;
    always @(posedge clkbr) begin
        free_s1 <= free_tgl; free_s2 <= free_s1;
        if (rx_push && rx_free != 4'd0) begin
            full_tgl[wslot] <= !full_tgl[wslot];
            if (wslot) len1 <= rx_len; else len0 <= rx_len;
            wslot <= !wslot;
        end
        // free slots as seen from clkbr: a slot is busy while its toggles differ
        rx_free <= 4'd2 - {3'd0, (full_tgl[0] != free_s2[0])} - {3'd0, (full_tgl[1] != free_s2[1])}
                        - {3'd0, (rx_push && rx_free != 4'd0)};
    end

    // ---- clk16 side
    (* ASYNC_REG = "TRUE" *) reg [1:0] full_s1 = 2'b00, full_s2 = 2'b00;
    reg        rslot = 1'b0;
    reg        busy = 1'b0;                 // parsing a slot
    reg [10:0] ridx = 11'd0, rlen = 11'd0;
    reg  [7:0] q = 8'd0;
    reg        q_ok = 1'b0;                 // q holds byte ridx-1 (one clock of RAM latency)
    reg  [7:0] sub = 8'd0;
    reg  [3:0] hdr = 4'd0;                  // ROM: address bytes still to come; RTC / PADS: byte index
    reg        rom_first = 1'b0;            // ROM: the frame's first data byte is next
    reg        nv_addr_set = 1'b0;          // NV_WRITE: the address byte came
    reg  [7:0] pad_lo = 8'd0;
    // a key byte waits (the pipeline stalls) while the SMC key queue is full
    wire       stall = q_ok && ridx != 11'd1 && sub == 8'h02 && kbd_full;

    always @(posedge clk16) begin
        full_s1 <= full_tgl; full_s2 <= full_s1;
        rom_we <= 1'b0; kbd_valid <= 1'b0; mse_valid <= 1'b0; rtc_set <= 1'b0; nv_we <= 1'b0; nv_clear <= 1'b0;
        ram_we <= 1'b0; peek_req <= 1'b0;
`ifdef X16_CONFIG
        cfg_we <= 1'b0;
`endif
        if (rom_bytes >= 20'd262144) rom_valid <= 1'b1;
        if (!busy) begin
            q_ok <= 1'b0;
            if (full_s2[rslot] != free_tgl[rslot]) begin
                // the length was captured in clkbr before the toggle; two flip-flops later it is stable
                busy <= 1'b1; ridx <= 11'd0; rlen <= rslot ? len1 : len0; hdr <= 4'd0;
            end
        end else if (!stall) begin
            // read pipeline: address ridx this clock, data in q next clock
            q    <= mem[{rslot, ridx}];
            q_ok <= (ridx < rlen);
            if (ridx < rlen) ridx <= ridx + 11'd1;
            if (q_ok) begin
                if (ridx == 11'd1) begin
                    sub <= q; frames <= frames + 8'd1;
                    hdr <= (q == 8'h01 || q == 8'h08) ? 4'd3 : 4'd0;
                    rom_first <= 1'b1; nv_addr_set <= 1'b0;
                    if (q == 8'h07) nv_clear <= 1'b1;
`ifdef X16_CONFIG
                    if (q == 8'h00 || q > 8'h0B) dropped <= dropped + 8'd1;
`else
                    if (q == 8'h00 || q > 8'h0A) dropped <= dropped + 8'd1;
`endif
                end else case (sub)
                    8'h01: if (hdr != 4'd0) begin
                               rom_addr <= {rom_addr[10:0], q}; hdr <= hdr - 4'd1;
                           end else if (machine_in_reset) begin
                               rom_we <= 1'b1; rom_data <= q;
                               rom_first <= 1'b0;
                               if (rom_first && rom_addr == 19'd0) begin   // a new load starts
                                   rom_bytes <= 20'd1; rom_valid <= 1'b0;
                               end else rom_bytes <= rom_bytes + 20'd1;
                               if (rom_we) rom_addr <= rom_addr + 19'd1;
                           end else dropped <= dropped + 8'd1;
                    8'h02: begin kbd_valid <= 1'b1; kbd_code <= q; end
                    8'h03: begin mse_valid <= 1'b1; mse_byte <= q; end
                    8'h04: begin
                               rtc_set_time <= {q, rtc_set_time[55:8]};   // sec first: ends in [7:0]
                               hdr <= hdr + 4'd1;
                               if (hdr == 4'd6) rtc_set <= 1'b1;
                           end
                    8'h05: begin                                 // present, then 4 x (lo, hi)
                               hdr <= hdr + 4'd1;
                               if (hdr == 4'd0) snes_present <= q[3:0];
                               else if (!hdr[0]) begin           // hi byte of pad (hdr-2)/2
                                   case (hdr[3:1])
                                       3'd1: snes_btn[11:0]  <= {q[3:0], pad_lo};
                                       3'd2: snes_btn[23:12] <= {q[3:0], pad_lo};
                                       3'd3: snes_btn[35:24] <= {q[3:0], pad_lo};
                                       3'd4: snes_btn[47:36] <= {q[3:0], pad_lo};
                                       default: ;
                                   endcase
                               end else pad_lo <= q;
                           end
                    8'h08: if (hdr != 4'd0) begin
                               ram_waddr <= {ram_waddr[12:0], q}; hdr <= hdr - 4'd1;
                           end else begin
                               ram_we <= 1'b1; ram_wdata <= q;
                               if (ram_we) ram_waddr <= ram_waddr + 21'd1;
                           end
                    8'h09: cpu_halt <= q[0];
`ifdef X16_CONFIG
                    8'h0B: begin cfg_we <= 1'b1; cfg_byte <= q; end
`endif
                    8'h0A: begin                                 // PEEK: address high, low
                               hdr <= hdr + 4'd1;
                               if (hdr == 4'd0) peek_addr[15:8] <= q;
                               else if (hdr == 4'd1) begin peek_addr[7:0] <= q; peek_req <= 1'b1; end
                           end
                    8'h06: if (!nv_addr_set) begin
                               nv_waddr <= q[5:0]; nv_addr_set <= 1'b1;
                           end else begin
                               nv_we <= 1'b1; nv_wdata <= q;
                               if (nv_we) nv_waddr <= nv_waddr + 6'd1;
                           end
                    default: ;
                endcase
            end
            if (!q_ok && ridx >= rlen) begin
                // every byte read and consumed (or an empty frame): free the slot
                busy <= 1'b0; free_tgl[rslot] <= !free_tgl[rslot]; rslot <= !rslot;
            end
        end
    end
endmodule

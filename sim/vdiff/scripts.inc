// scripts.inc -- register scripts for vdiff.cpp.  Every script is a fixed sequence of bus
// cycles (no feedback from the models), so both models always see identical stimulus.
// Register numbers are VERA offsets ($9F20 + n).  VRAM map: PSG $1F9C0, palette $1FA00,
// sprite attributes $1FC00.

enum { ADDR_L = 0x00, ADDR_M, ADDR_H, DATA0, DATA1, CTRL, IEN, ISR, IRQLINE,
       DC9 = 0x09, DCA, DCB, DCC, L0CFG = 0x0D, L0MAP, L0TILE, L0HS_L, L0HS_H, L0VS_L, L0VS_H,
       L1CFG = 0x14, L1MAP, L1TILE, L1HS_L, L1HS_H, L1VS_L, L1VS_H,
       ACTRL = 0x1B, ARATE, ADATA, SPIDATA, SPICTRL };

static const uint32_t FRAME = 525 * 256;   // CPU cycles per frame

// display on: VGA, layers + sprites as given
static void video_on(Script &s, uint8_t layers = 0x70, uint8_t mode = 1) { s.dc(0); s.W(DC9, layers | mode); }

// random VRAM content below the PSG/palette/sprite area, at one write per 2 CPU cycles
static void fill_vram_random(Script &s, uint32_t from = 0, uint32_t to = 0x1F9C0) {
    s.poke_rnd(from, to - from, 1);
}

static void random_palette(Script &s, int n = 512) { s.poke_rnd(0x1FA00, n, 1); }

// a layer configuration: map h/w (7:6, 5:4), T256C (3), bitmap (2), depth (1:0)
static void layer_cfg(Script &s, int layer, uint8_t cfg, uint8_t map, uint8_t tile, uint16_t hs, uint16_t vs) {
    uint8_t b = layer ? L1CFG : L0CFG;
    s.W(b, cfg); s.W(b + 1, map); s.W(b + 2, tile);
    s.W(b + 3, hs & 0xff); s.W(b + 4, (hs >> 8) & 0x0f); s.W(b + 5, vs & 0xff); s.W(b + 6, (vs >> 8) & 0x0f);
}

static std::vector<Script> make_scripts() {
    std::vector<Script> v;

    // ------------------------------------------------------------------ power-on state
    { Script s; s.name = "power_on"; s.end_cycle = Script::line_cycle(2, 10); s.ppm("f0"); v.push_back(s); }

    // ------------------------------------------------------------------ power-up palette and sprite RAM
    // No palette or sprite attribute writes: shows all 256 power-up colours (palette_ram.mem)
    // through an 8 bpp bitmap at 2x scale, and sprites enabled on all-zero attributes.
    {
        Script s; s.name = "default_palette"; s.rng = 7;
        s.addr(0, 0, 1);
        for (uint32_t i = 0; i < 320 * 240; i++) s.W(DATA0, (i % 320) * 256 / 320 ^ ((i / 320) & 0x0F), 1);
        layer_cfg(s, 0, 0x07, 0x00, 0x00, 0, 0);     // 8 bpp bitmap, 320 wide
        s.dc(0); s.W(DCA, 64); s.W(DCB, 64); s.W(DCC, 0x2A);
        video_on(s, 0x50);
        s.until(Script::line_cycle(3, 0)); s.ppm("palette");
        s.end_cycle = Script::line_cycle(4, 10);
        v.push_back(s);
    }

    // ------------------------------------------------------------------ every register, version
    {
        Script s; s.name = "regs_version"; s.rng = 11;
        for (int dc = 0; dc < 64; dc++) {           // DC_VER0..3 (DCSEL 63) and the default branch
            s.ctrl(dc, dc & 1);
            for (int a = DC9; a <= DCC; a++) s.R(a);
        }
        for (int dc : {0, 1, 2, 3, 4, 5, 6, 63}) {   // read every address under the used DCSELs
            s.ctrl(dc, 0);
            for (int a = 0; a < 0x20; a++) if (a != DATA0 && a != DATA1 && a != SPIDATA) s.R(a);
        }
        s.ctrl(0, 0);
        for (int i = 0; i < 300; i++) {             // layer / display registers: write, read back
            static const uint8_t regs[] = {L0CFG, L0MAP, L0TILE, L0HS_L, L0HS_H, L0VS_L, L0VS_H, L1CFG, L1MAP,
                                           L1TILE, L1HS_L, L1HS_H, L1VS_L, L1VS_H, DCA, DCB, DCC, ARATE, IRQLINE};
            uint8_t r = regs[s.rnd() % sizeof(regs)];
            s.W(r, s.rb()); s.R(r);
        }
        for (int sel = 0; sel < 2; sel++) {
            s.ctrl(0, sel);
            for (int i = 0; i < 20; i++) { s.W(ADDR_L, s.rb()); s.W(ADDR_M, s.rb()); s.W(ADDR_H, s.rb()); s.R(ADDR_L); s.R(ADDR_M); s.R(ADDR_H); }
        }
        s.ctrl(1, 0);
        for (int i = 0; i < 40; i++) { uint8_t r = DC9 + (s.rnd() & 3); s.W(r, s.rb()); s.R(r); }
        s.ctrl(0, 0);
        s.end_cycle = FRAME / 3;
        v.push_back(s);
    }

    // ------------------------------------------------------------------ VRAM ports, every increment
    {
        Script s; s.name = "vram_incr"; s.rng = 22;
        for (int sel = 0; sel < 2; sel++)
            for (int incr = 0; incr < 16; incr++)
                for (int decr = 0; decr < 2; decr++) {
                    uint32_t a = s.rnd() & 0x1FFFF;
                    if ((s.rnd() & 7) == 0) a = decr ? 0x00003 : 0x1FFFD;   // wrap-around
                    s.addr(sel, a, incr, decr);
                    for (int i = 0; i < 8; i++) s.W(sel ? DATA1 : DATA0, s.rb(), s.rnd() % 4);
                    s.R(ADDR_L); s.R(ADDR_M); s.R(ADDR_H);
                    s.addr(sel, a, incr, decr);
                    s.addr(sel ^ 1, a, incr, decr);
                    for (int i = 0; i < 8; i++) { s.R(DATA0, s.rnd() % 4); s.R(DATA1, s.rnd() % 4); }
                }
        // read-modify-write like INC/ROL DATA0 on a 65C02: read, dummy read, write, back to back
        s.addr(0, 0x01000, 1);
        for (int i = 0; i < 64; i++) { s.R(DATA0, 0); s.R(DATA0, 0); s.W(DATA0, s.rb(), 2); }
        // back-to-back cycles (gap 0) on both ports
        s.addr(0, 0x02000, 1); s.addr(1, 0x03000, 2);
        for (int i = 0; i < 200; i++) { uint8_t r = (s.rnd() & 1) ? DATA0 : DATA1; if (s.rnd() & 1) s.W(r, s.rb(), 0); else s.R(r, 0); }
        // nibble addressing (FX 4-bit mode): nibble increment and nibble address bits
        s.ctrl(2, 0); s.W(DC9, 0x04);
        for (int sel = 0; sel < 2; sel++)
            for (int nibinc = 0; nibinc < 2; nibinc++)
                for (int nib = 0; nib < 2; nib++)
                    for (int decr = 0; decr < 2; decr++) {
                        uint32_t a = 0x04000 + (s.rnd() & 0xFFF);
                        s.addr(sel, a, s.rnd() % 3, decr, nibinc, nib);
                        for (int i = 0; i < 10; i++) s.W(sel ? DATA1 : DATA0, s.rb(), s.rnd() % 3);
                        s.addr(sel, a, s.rnd() % 3, decr, nibinc, nib);
                        for (int i = 0; i < 10; i++) s.R(sel ? DATA1 : DATA0, s.rnd() % 3);
                        s.R(ADDR_H);
                    }
        s.ctrl(2, 0); s.W(DC9, 0x00); s.ctrl(0, 0);
        s.end_cycle = FRAME / 2;
        v.push_back(s);
    }

    // ------------------------------------------------------------------ layers: every mode and depth
    // 8 raster bands per frame, each with a new configuration of both layers.
    {
        Script s; s.name = "layers"; s.rng = 33;
        fill_vram_random(s);
        random_palette(s);
        video_on(s, 0x30);
        const uint64_t f0 = 3;                       // start after the fill (about 2 frames)
        int band = 0;
        for (int layer = 0; layer < 2; layer++)
            for (int bitmap = 0; bitmap < 2; bitmap++)
                for (int depth = 0; depth < 4; depth++)
                    for (int var = 0; var < 4; var++) {
                        uint64_t fr = f0 + band / 8, ln = (band % 8) * 64 + 8;
                        s.until(Script::line_cycle(fr, ln));
                        uint8_t mh = s.rnd() & 3, mw = s.rnd() & 3, t256 = (var & 1) ? 0x08 : 0;
                        uint8_t cfg = (mh << 6) | (mw << 4) | t256 | (bitmap << 2) | depth;
                        uint8_t map = s.rb(), tile = (s.rb() & 0xFC) | (var & 3);
                        layer_cfg(s, layer, cfg, map, tile, s.rnd() & 0xFFF, s.rnd() & 0xFFF);
                        layer_cfg(s, layer ^ 1, s.rb(), s.rb(), s.rb(), s.rnd() & 0xFFF, s.rnd() & 0xFFF);
                        // mostly 1:1, some 2x / 4x / fractional (extremes are in window_modes)
                        static const uint8_t hsc[8] = {128, 64, 128, 96, 128, 32, 128, 200};
                        static const uint8_t vsc[8] = {128, 128, 64, 128, 77, 128, 32, 160};
                        s.W(DCA, hsc[(var + (layer << 2)) & 7]);
                        s.W(DCB, vsc[(var + (bitmap << 2)) & 7]);
                        s.W(DCC, s.rb());
                        if (band % 8 == 0) s.ppm("band" + std::to_string(band));
                        band++;
                    }
        s.end_cycle = Script::line_cycle(f0 + band / 8 + 1, 20);
        v.push_back(s);
    }

    // ------------------------------------------------------------------ window, scaling, output modes
    {
        Script s; s.name = "window_modes"; s.rng = 44;
        fill_vram_random(s, 0, 0x10000);
        random_palette(s);
        layer_cfg(s, 0, 0x02, 0x00, 0x20, 0, 0);      // 4bpp tiles
        layer_cfg(s, 1, 0x07, 0x00, 0x40, 0, 0);      // 8bpp bitmap
        video_on(s, 0x30);
        uint64_t f = 2;
        for (int i = 0; i < 8; i++) {                  // active window + border, scale, per band
            s.until(Script::line_cycle(f, 60 * i + 4));
            s.dc(1); s.W(DC9, s.rb()); s.W(DCA, s.rb()); s.W(DCB, s.rb() & 0x7F); s.W(DCC, s.rb());
            s.dc(0); s.W(DCA, s.rb()); s.W(DCB, s.rb()); s.W(DCC, s.rb());
        }
        s.until(Script::line_cycle(f + 1, 0)); s.ppm("window");
        s.dc(1); s.W(DC9, 0); s.W(DCA, 640 >> 2); s.W(DCB, 0); s.W(DCC, 480 >> 1); s.dc(0);
        // output modes: 0 off, 2 NTSC composite, 3 RGB 15 kHz; chroma disable, 240p
        const uint8_t modes[] = {0x30, 0x32, 0x36, 0x3A, 0x33, 0x37, 0x3B, 0x31};
        for (int m = 0; m < 8; m++) {
            s.until(Script::line_cycle(f + 2 + 2 * m, 100));
            s.W(DC9, modes[m]);
            s.W(IEN, 0x03); s.W(IRQLINE, 100 + m);
            if (m == 1) s.ppm("ntsc");
            if (m == 4) s.ppm("rgb");
            for (int k = 0; k < 40; k++) { s.idle(1500); s.R(IEN); s.R(IRQLINE); s.R(DC9); s.W(ISR, 0x07); }
        }
        s.end_cycle = Script::line_cycle(f + 19, 0);
        v.push_back(s);
    }

    // ------------------------------------------------------------------ sprites and collisions
    {
        Script s; s.name = "sprites"; s.rng = 55;
        fill_vram_random(s, 0, 0x12000);
        random_palette(s);
        layer_cfg(s, 0, 0x01, 0x00, 0x80, 0, 0);
        video_on(s, 0x50);
        s.W(IEN, 0x05);                              // VSYNC + SPRCOL
        for (int fr = 0; fr < 5; fr++) {
            s.until(Script::line_cycle(2 + fr, 482));
            s.addr(0, 0x1FC00, 1);
            for (int i = 0; i < 128; i++) {
                uint32_t data = (s.rnd() & 0x1FFFF) >> 5;
                uint16_t x = (s.rnd() % 720), y = (s.rnd() % 520);
                if (fr >= 3 && i < 40) { x = 200 + (i % 8) * 20; y = 100 + (i / 8) * 4; }  // pile-up on lines
                s.W(DATA0, data & 0xff, 1);
                s.W(DATA0, ((s.rnd() & 1) << 7) | ((data >> 8) & 0x0F), 1);
                s.W(DATA0, x & 0xff, 1); s.W(DATA0, x >> 8, 1);
                s.W(DATA0, y & 0xff, 1); s.W(DATA0, y >> 8, 1);
                s.W(DATA0, (s.rb() & 0xF0) | (1 + s.rnd() % 3) << 2 | (s.rnd() & 3), 1);   // mask, z>0, flips
                s.W(DATA0, s.rb(), 1);                                                      // size, palette
            }
            if (fr == 3) s.ppm("pileup");
            for (int k = 0; k < 30; k++) { s.idle(3000); s.R(ISR); s.R(IEN); s.W(ISR, s.rnd() & 7); }
        }
        s.end_cycle = Script::line_cycle(8, 0);
        v.push_back(s);
    }

    // ------------------------------------------------------------------ line / VSYNC IRQ, scanline
    {
        Script s; s.name = "irq_scanline"; s.rng = 66;
        layer_cfg(s, 0, 0x00, 0x00, 0x00, 0, 0);
        video_on(s, 0x10);
        uint16_t lines[] = {0, 1, 2, 255, 256, 257, 479, 480, 481, 511, 520, 524};
        uint64_t c = Script::line_cycle(0, 300);
        for (uint16_t ln : lines) {
            s.until(c);
            s.W(IRQLINE, ln & 0xff);
            s.W(IEN, (ln & 0x100 ? 0x80 : 0) | 0x03);
            for (int k = 0; k < 60; k++) {
                s.idle(500 + s.rnd() % 1500);
                s.R(ISR); s.R(IRQLINE); s.R(IEN);
                if (s.rnd() & 1) s.W(ISR, s.rnd() & 7);
            }
            c += FRAME;
        }
        // scanline read-back densely during one frame, all IRQ enables toggled
        s.until(c);
        for (int k = 0; k < 2000; k++) { s.R(IRQLINE, s.rnd() % 40); s.R(IEN, 0); if ((k & 63) == 0) s.W(IEN, s.rb() & 0x8F); }
        s.end_cycle = c + FRAME + 100;
        v.push_back(s);
    }

    // ------------------------------------------------------------------ PSG
    {
        Script s; s.name = "psg"; s.rng = 77;
        s.poke_rnd(0x1F9C0, 64, 1);                  // 16 voices: freq, R/L + volume, waveform + width
        s.idle(FRAME / 4);
        for (int w = 0; w < 4; w++) {                // each waveform on all voices, loud, both sides
            s.addr(0, 0x1F9C0, 1);
            for (int i = 0; i < 16; i++) {
                s.W(DATA0, s.rb(), 1); s.W(DATA0, s.rb() & 0x3F, 1);
                s.W(DATA0, 0xC0 | (32 + (s.rnd() & 31)), 1); s.W(DATA0, (w << 6) | (s.rnd() & 0x3F), 1);
            }
            s.idle(FRAME / 6);
        }
        for (int k = 0; k < 200; k++) { s.addr(0, 0x1F9C0 + (s.rnd() & 63), 0); s.W(DATA0, s.rb()); s.idle(400); }
        s.end_cycle = FRAME * 3;
        v.push_back(s);
    }

    // ------------------------------------------------------------------ PCM FIFO, AFLOW IRQ
    {
        Script s; s.name = "pcm"; s.rng = 88;
        const uint8_t ctrls[] = {0x0F, 0x1F, 0x2F, 0x3F, 0x38, 0x25, 0x10, 0x00};
        const uint8_t rates[] = {128, 64, 127, 1, 128, 200, 32, 128};
        s.W(IEN, 0x08);                              // AFLOW
        for (int m = 0; m < 8; m++) {
            s.W(ARATE, 0);
            s.W(ACTRL, 0x80 | ctrls[m]);             // FIFO reset + format/volume
            for (int i = 0; i < 4200; i++) { s.W(ADATA, s.rb(), 1); if ((i & 511) == 0) s.R(ACTRL); }
            s.R(ACTRL); s.R(ISR);
            s.W(ARATE, rates[m]);
            for (int k = 0; k < 30; k++) {           // drain (to below 1/4: AFLOW), refill a bit, watch flags/IRQ
                s.idle(6000); s.R(ACTRL); s.R(ISR); s.R(ARATE);
                if (k % 7 == 3) for (int i = 0; i < 300; i++) s.W(ADATA, s.rb(), 1);
            }
        }
        s.W(ARATE, 0); s.W(ACTRL, 0x80);
        s.end_cycle = 0;
        v.push_back(s);
    }

    // ------------------------------------------------------------------ SPI controller
    {
        Script s; s.name = "spi"; s.rng = 99;
        s.W(SPICTRL, 0x02);                          // slow, deselected: clocks with CS high
        for (int i = 0; i < 10; i++) { s.W(SPIDATA, 0xFF); s.idle(170); s.R(SPICTRL); }
        s.W(SPICTRL, 0x03);                          // slow, selected
        for (int i = 0; i < 6; i++) { s.W(SPIDATA, s.rb()); for (int k = 0; k < 12; k++) { s.idle(15); s.R(SPICTRL); } s.R(SPIDATA); }
        s.W(SPICTRL, 0x01);                          // fast
        for (int i = 0; i < 64; i++) { s.W(SPIDATA, s.rb()); s.R(SPICTRL, 0); s.R(SPICTRL, 1); s.R(SPIDATA); }
        s.W(SPICTRL, 0x05);                          // auto-TX: the KERNAL's 9-cycle read loop
        s.R(SPIDATA, 3);
        for (int i = 0; i < 512; i++) s.R(SPIDATA, 8);
        for (int i = 0; i < 128; i++) s.R(SPIDATA, s.rnd() % 6);   // faster than the SPI: overlapped
        s.W(SPICTRL, 0x07);                          // auto-TX in slow mode
        for (int i = 0; i < 8; i++) s.R(SPIDATA, 200);
        s.W(SPICTRL, 0x01);
        for (int i = 0; i < 32; i++) { s.W(SPIDATA, s.rb(), s.rnd() % 4); s.R(SPIDATA, s.rnd() % 4); }
        s.W(SPICTRL, 0x00);
        s.end_cycle = 0;
        v.push_back(s);
    }

    // ------------------------------------------------------------------ FX: cache fill / write, transparency, 4-bit
    {
        Script s; s.name = "fx_cache"; s.rng = 111;
        fill_vram_random(s, 0x00000, 0x02000);
        s.poke_fill(0x02000, 512, 0x00);             // zero bytes and nibbles for transparency
        s.poke_rnd(0x02200, 512, 1);
        const uint8_t ctl[] = {0x20, 0x24, 0x40, 0x44, 0xC0, 0xC4, 0x60, 0x64, 0xE0, 0xE4,
                               0x10, 0x14, 0x50, 0x54, 0x30, 0x08, 0x48, 0x80, 0x84, 0x70};
        for (uint8_t c : ctl) {
            s.ctrl(2, 0);
            s.W(DC9, c);
            s.W(DCC, s.rb() & 0x0F);                 // cache byte/nibble index, increment mode
            s.addr(0, 0x00000 + (s.rnd() & 0x3FF), s.rnd() % 4);
            s.addr(1, 0x02000 + (s.rnd() & 0x3FF), s.rnd() % 4, 0, s.rnd() & 1, s.rnd() & 1);
            s.ctrl(2, 0);
            for (int i = 0; i < 60; i++) {
                int op = s.rnd() % 5;
                if (op == 0) s.R(DATA0, s.rnd() % 3);
                else if (op == 1) s.R(DATA1, s.rnd() % 3);
                else if (op == 2) s.W(DATA0, (s.rnd() & 1) ? 0 : s.rb(), s.rnd() % 3);
                else if (op == 3) s.W(DATA1, (s.rnd() & 1) ? 0 : s.rb(), s.rnd() % 3);
                else s.W(DCC, s.rb() & 0x0F);
            }
            s.ctrl(6, 0);                            // cache loaded directly
            for (int r = DC9; r <= DCC; r++) s.W(r, s.rb());
            s.ctrl(2, 0);
            for (int i = 0; i < 20; i++) s.W(DATA0, s.rb(), 1);
            s.W(DC9, 0x00);
            s.addr(0, 0x00000, 1);
            for (int i = 0; i < 40; i++) s.R(DATA0, 1);
        }
        s.end_cycle = 0;
        v.push_back(s);
    }

    // ------------------------------------------------------------------ FX: multiplier / accumulator
    {
        Script s; s.name = "fx_mult"; s.rng = 122;
        for (int k = 0; k < 120; k++) {
            s.ctrl(6, 0);
            for (int r = DC9; r <= DCC; r++) s.W(r, s.rb());          // operands A (15:0), B (31:16)
            s.ctrl(2, 0);
            s.W(DCC, (s.rnd() & 0x70) | (k % 9 == 0 ? 0x80 : 0) | (s.rnd() & 0x0F));  // mult, sub, accumulate, reset
            s.W(DC9, 0x40 | (s.rnd() & 0x80));                        // cache write (+ transparency)
            s.addr(0, 0x08000 + k * 8, 1);
            s.ctrl(2, 0);
            for (int i = 0; i < 4; i++) s.W(DATA0, s.rb(), 2);        // writes the 32-bit result
            s.ctrl(6, 0);
            if (s.rnd() & 1) s.R(DCA, s.rnd() % 3);                   // accumulate
            if (s.rnd() & 1) s.R(DCA, 0);
            if ((s.rnd() & 7) == 0) s.R(DC9);                         // reset accumulator
            s.ctrl(2, 0);
            s.W(DATA0, s.rb(), 1);
            s.W(DC9, 0x00);
            s.addr(0, 0x08000 + k * 8, 1);
            for (int i = 0; i < 8; i++) s.R(DATA0, 1);
        }
        s.end_cycle = 0;
        v.push_back(s);
    }

    // ------------------------------------------------------------------ FX: line draw helper
    {
        Script s; s.name = "fx_line"; s.rng = 133;
        s.poke_fill(0x00000, 2048, 0x11);
        for (int k = 0; k < 40; k++) {
            s.ctrl(2, 0);
            s.W(DC9, 0x01 | ((k & 1) ? 0x04 : 0) | ((k & 2) ? 0x80 : 0));   // line mode, 4-bit, transparency
            s.addr(0, (s.rnd() & 0x7FF), (k & 4) ? 9 : 1);
            s.addr(1, (s.rnd() & 0x7FF), 1 + (s.rnd() % 10), s.rnd() & 1, s.rnd() & 1, s.rnd() & 1);
            s.ctrl(3, 1);
            s.W(DC9, s.rb()); s.W(DCA, s.rb());                            // X increment (low, high + x32)
            s.W(DCB, s.rb()); s.W(DCC, s.rb());
            for (int i = 0; i < 40; i++) {
                int op = s.rnd() % 4;
                if (op == 0) s.W(DATA1, s.rb(), s.rnd() % 3);
                else if (op == 1) s.R(DATA1, s.rnd() % 3);
                else if (op == 2) s.W(DATA0, s.rb(), 1);
                else s.R(ADDR_L + (s.rnd() % 3));
            }
            if (k % 5 == 0) { s.dc(3); s.W(DCA, s.rb()); }                 // rewrite clears overflow bit
        }
        s.ctrl(2, 0); s.W(DC9, 0); s.ctrl(0, 0);
        s.end_cycle = 0;
        v.push_back(s);
    }

    // ------------------------------------------------------------------ FX: polygon filler
    {
        Script s; s.name = "fx_poly"; s.rng = 144;
        s.poke_fill(0x00000, 4096, 0x00);
        for (int k = 0; k < 40; k++) {
            s.ctrl(2, 0);
            s.W(DC9, 0x02 | ((k & 1) ? 0x04 : 0) | ((k & 2) ? 0x40 : 0) | ((k & 4) ? 0x80 : 0));
            s.W(DCA, (s.rb() & 0xFC) | (k & 8 ? 1 : 0) | (s.rnd() & 2));   // 2-bit polygon pixels
            s.addr(0, 0x00000 + (s.rnd() & 0x7FF), 1);
            s.addr(1, 0x00000 + (s.rnd() & 0x7FF), 9 + (s.rnd() & 3));      // +320 / row
            s.ctrl(3, 1);
            s.W(DC9, s.rb()); s.W(DCA, s.rb() & 0x87); s.W(DCB, s.rb()); s.W(DCC, s.rb() & 0x87);
            s.ctrl(4, 1);
            s.W(DC9, s.rb()); s.W(DCA, s.rb() & 0x83); s.W(DCB, s.rb()); s.W(DCC, s.rb() & 0x83);
            s.ctrl(5, 1);
            s.W(DC9, s.rb()); s.W(DCA, s.rb());
            for (int row = 0; row < 12; row++) {
                s.R(DATA1, 1);                                              // next row, computes fill length
                s.R(DCB); s.R(DCC);                                         // fill length (DCSEL 5)
                for (int i = 0; i < 1 + (s.rnd() % 6); i++) s.W(DATA0, s.rb(), 1);
                if (k & 8) s.W(DATA1, s.rb(), 1);                           // 2-bit poke
            }
        }
        s.ctrl(2, 0); s.W(DC9, 0); s.W(DCA, 0); s.ctrl(0, 0);
        s.end_cycle = 0;
        v.push_back(s);
    }

    // ------------------------------------------------------------------ FX: affine helper
    {
        Script s; s.name = "fx_affine"; s.rng = 155;
        fill_vram_random(s, 0x00000, 0x08000);
        for (int k = 0; k < 48; k++) {               // k >= 32: start inside small maps
            s.ctrl(2, 0);
            s.W(DC9, 0x03 | ((k & 1) ? 0x04 : 0) | ((k & 2) ? 0x20 : 0) | ((k & 4) ? 0x40 : 0));
            s.W(DCA, (s.rb() & 0x1C) | (k & 8 ? 0x02 : 0));                // tile base, clip
            s.W(DCB, (s.rb() & 0x3C) | (k & 3));                            // map base, map size
            s.addr(0, 0x0A000 + (s.rnd() & 0xFFF), 1);
            s.addr(1, 0, 0);
            s.ctrl(3, 1);
            s.W(DC9, s.rb()); s.W(DCA, s.rb()); s.W(DCB, s.rb()); s.W(DCC, s.rb());
            s.ctrl(4, 1);
            if (k < 32) { s.W(DC9, s.rb()); s.W(DCA, s.rb() & 0x87); s.W(DCB, s.rb()); s.W(DCC, s.rb() & 0x87); }
            else        { s.W(DC9, s.rb() & 0x1F); s.W(DCA, s.rb() & 0x80); s.W(DCB, s.rb() & 0x1F); s.W(DCC, s.rb() & 0x80); }
            s.ctrl(5, 1);
            s.W(DC9, s.rb()); s.W(DCA, s.rb());
            if (k >= 32) { s.ctrl(3, 1); s.W(DC9, s.rb() & 0x3F); s.W(DCA, 0); s.W(DCB, s.rb() & 0x3F); s.W(DCC, 0); }
            for (int i = 0; i < 64; i++) {
                s.R(DATA1, s.rnd() % 3);
                if (k & 4) s.W(DATA0, s.rb(), 1);
                if ((i & 15) == 15) { s.R(ADDR_L); s.R(ADDR_M); s.R(ADDR_H); }
            }
        }
        s.ctrl(2, 0); s.W(DC9, 0); s.ctrl(0, 0);
        s.end_cycle = 0;
        v.push_back(s);
    }

    // ------------------------------------------------------------------ everything at once, random
    for (int seed = 1; seed <= 4; seed++) {
        Script s; s.name = "fuzz" + std::to_string(seed); s.rng = 1000 + seed;
        fill_vram_random(s, 0, 0x1F9C0);
        random_palette(s);
        s.poke_rnd(0x1FC00, 1024, 1);
        video_on(s, 0x70);
        s.W(IEN, 0x0F);
        const uint8_t dcs[] = {0, 0, 1, 2, 2, 3, 4, 5, 6, 63};
        for (int k = 0; k < 6000; k++) {
            int op = s.rnd() % 10;
            uint8_t r = s.rnd() & 0x1F;
            if (op < 3) { s.ctrl(dcs[s.rnd() % 10], s.rnd() & 1); continue; }
            if (r == CTRL) continue;                      // CTRL only via ctrl() (bit 7 = reconfigure)
            if (r == DC9 && s.dcsel == 0 && (s.rnd() & 3)) { s.W(DC9, 0x71 | (s.rnd() & 0x0C)); continue; }
            if (op < 7) s.W(r, s.rb(), s.rnd() % 5); else s.R(r, s.rnd() % 5);
        }
        s.ctrl(2, 0); s.W(DC9, 0);
        s.end_cycle = 0;
        v.push_back(s);
    }

    // ------------------------------------------------------------------ 65C816 16-bit accesses: two registers in
    // consecutive CPU cycles (needs the reference at upstream ceb7c08 = PR #41; v48.0.1 has the defect)
    {
        Script s; s.name = "b2b816"; s.rng = 816;
        auto W16 = [&](uint8_t a, uint16_t v) { s.W(a, v & 0xff, 0); s.W(a + 1, v >> 8, 1 + s.rnd() % 4); };
        auto R16 = [&](uint8_t a) { s.R(a, 0); s.R(a + 1, 1 + s.rnd() % 4); };
        auto w = [&]() { return (uint16_t)(s.rnd() & 0xffff); };
        fill_vram_random(s, 0x10000, 0x10400);
        s.ctrl(0, 0);
        for (int k = 0; k < 64; k++) {
            s.W(ADDR_H, 0x11); W16(ADDR_L, w()); s.R(ADDR_L); s.R(ADDR_M); s.R(ADDR_H); R16(ADDR_L);     // address pair
            s.R(ADDR_L, 0); s.R(ADDR_M, 1); s.W(ADDR_M, s.rb(), 0); s.W(ADDR_L, s.rb(), 2); R16(ADDR_L); // INC: high first
        }
        s.addr(0, 0x10000, 1); s.addr(1, 0x10100, 1);
        for (int i = 0; i < 200; i++) W16(DATA0, w());                                  // DATA0 + DATA1
        s.addr(0, 0x10000, 1); s.addr(1, 0x10100, 1);
        for (int i = 0; i < 200; i++) R16(DATA0);
        s.addr(0, 0x10000, 1); s.addr(1, 0x10100, 1);
        for (int i = 0; i < 400; i++) { s.R(DATA0); s.R(DATA1); }
        for (int i = 0; i < 32; i++) {
            s.addr(0, 0x10200 + i, 1); W16(DATA1, w() & 0x017f); s.ctrl(0, 0);           // DATA1 + CTRL
            W16(ADDR_H, w()); R16(ADDR_H); s.R(ADDR_L); s.R(ADDR_M);                     // ADDR_H + DATA0
            W16(L0HS_L, w()); s.R(L0HS_L); s.R(L0HS_H); W16(L1VS_L, w()); R16(L1VS_L);   // scroll pairs
        }
        for (int i = 0; i < 1500; i++) {                                                 // any pair (CTRL bit 7 never set)
            uint8_t r = s.rnd() % 31; uint16_t v = w();
            if (r == CTRL - 1 || r == CTRL) v &= 0x7f7f;
            if (s.rnd() & 1) W16(r, v); else R16(r);
        }
        s.ctrl(2, 0); s.W(DC9, 0); s.ctrl(0, 0);
        s.end_cycle = 0;
        v.push_back(s);
    }

    return v;
}

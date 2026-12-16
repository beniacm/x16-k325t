// tb_x16b.cpp -- board top 3 (k325t/rtl/x16_board.v) with the bench playing the Linux module over
// the real SPI bridge, as m65d / m65io would (top 3 steps 5-8 below):
//   1  INPUT ctrl b0 = 1 (hold the machine), RTC_SET, the ROM (256 KB) in CORE_PUT frames
//      (sub-command 01, 2040 data bytes each: a frame is at most 2047 bytes, only while STATUS 61 shows a free slot),
//      STATUS 60 b3 (ROM complete) and 68-70 (bytes) checked, then ctrl b0 = 0
//   2  boot to READY: text screen decoded from VRAM; meanwhile the SD service loop serves sector
//      reads from the card image (STATUS flags b0 -> SD_PUT 0x10) and writes (b2 -> SD_GET 0x11 +
//      SD_WACK 0x12) like m65io (one demand read per STATUS poll, no read-ahead)
//   3  typing via KEYS frames (sub-command 02, IBM key numbers): PRINT 6*7 -> 42
//   4  DOS"$" -> directory of the card image
//   5  machine reset (INPUT ctrl b0 pulse, as m65ctl reset): STATUS keeps "ROM valid" and the byte
//      count, READY comes back (the top-2 bug: the status showed no ROM after a reset)
//   6  NVRAM: the shadow (STATUS 72..135) read twice = equal; NV_CLEAR drops the dirty flag;
//      with X16B_PADS_NV=1 (sys/ with the NVRAM write port): NV_WRITE preload read back
//   7  pads (X16B_PADS_NV=1): a PADS frame, PRINT JOY(1) shows the pressed buttons
//   8  the Linux picture: the bench sends a 720x576p50 BT.656 test picture (54 MHz) all along;
//      VIDEO b0 = 1 -> the HDMI frame is the buffer's centre 640x480 (white marks at the visible
//      corners, none from the cut borders); VIDEO b0 = 0 -> the X16's picture again
// Clocks as on the board (one MMCM, edges aligned at t = 0): clk16 62.5 ns, clk25 40 ns, clk100 10 ns,
// clkbr 6.0 ns; time unit 0.125 ns.  SPI master at 40 MHz (as m65io's "40 MHz" request on the
// Radxa: really 33 or 49.5 MHz).
// Environment: X16B_ROM (rom.bin, required, not included), X16B_SD (card image, required: e.g. made by
//              make_card.sh), X16B_SD_FILE (a file in its root, default HELLO.PRG), X16B_OUT (frames),
//              X16B_MAXSEC (simulated seconds, default 6).
#include <cstdio>
#include <cmath>
#include <algorithm>
#include <cstdlib>
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>
#include <deque>
#include "verilated.h"
#include "Vx16_sys.h"
#include "Vx16_sys___024root.h"

double sc_time_stamp() { return 0; }
static Vx16_sys *m;
static Vx16_sys___024root *R;
#include "vram_access.h"
// x16c816: the turbo build has the memories and the CPU one level deeper (sys.tcore)
#ifdef X16_TURBO
#define SYSPATH(x) x16_board__DOT__sys__DOT__tcore__DOT__##x
#define CPUPATH(x) x16_board__DOT__sys__DOT__tcore__DOT__cpu__DOT__##x
#else
#define SYSPATH(x) x16_board__DOT__sys__DOT__##x
#define CPUPATH(x) x16_board__DOT__sys__DOT__cpu__DOT__##x
#endif

static uint64_t t = 0;
#ifdef X16_TURBO
// turbo build: clkf = 3 x clk16 phase-aligned; time unit 0.125 / 3 ns so that every clock has an integer half period
static const uint64_t H16 = 750, H25 = 480, H100 = 120, HBR = 75, HBT = 222, HF = 250;
static const double UNIT_NS = 0.125 / 3;
#else
static const uint64_t H16 = 250, H25 = 160, H100 = 40, HBR = 25, HBT = 74;   // clkbr ~160 MHz, bt_clk ~54 MHz
static const double UNIT_NS = 0.125;
#endif
static int fails = 0;
static void check(bool ok, const char *what) { printf("  %-62s %s\n", what, ok ? "ok" : "FAIL"); fflush(stdout); if (!ok) fails++; }

// ---------------------------------------------------------------- BT.656 source: 720x576p50, 54 MHz
// line = 1728 bytes: EAV, 280 fill bytes (80 10), SAV, 1440 active bytes (Cb Y Cr Y); 625 lines,
// active 24..599.  Picture: black (Y 16) with white (Y 235) marks: two inside the visible window
// (buffer x 40..79 / y 48..95 and x 640..679 / y 480..527) and two in the cut borders.
static int bt_line = 0, bt_pos = 0;
static bool bt_white(int x, int y) {
    return (x >= 40 && x < 80 && y >= 48 && y < 96) || (x >= 640 && x < 680 && y >= 480 && y < 528) ||
           (x >= 680 && y < 48) || (x < 40 && y >= 200 && y < 240);
}
static uint8_t bt_next() {
    bool vb = bt_line < 24 || bt_line >= 600;
    auto xy = [&](int h) { int f = 0, v = vb; return (uint8_t)(0x80 | f << 6 | v << 5 | h << 4 | (v ^ h) << 3 | (f ^ h) << 2 | (f ^ v) << 1 | (f ^ v ^ h)); };
    int p = bt_pos; uint8_t b;
    if (p < 4) b = p == 0 ? 0xFF : p < 3 ? 0x00 : xy(1);
    else if (p < 284) b = ((p - 4) & 1) ? 0x10 : 0x80;
    else if (p < 288) b = p == 284 ? 0xFF : p < 287 ? 0x00 : xy(0);
    else { int k = p - 288; if (!(k & 1) || vb) b = (k & 1) ? 0x10 : 0x80; else b = bt_white(k / 2, bt_line - 24) ? 235 : 16; }
    if (++bt_pos == 1728) { bt_pos = 0; if (++bt_line == 625) bt_line = 0; }
    return b;
}
// HDMI-side capture (clk25): one frame of 640x480 RGB when requested
static bool cap_on = false, cap_done = false; static int cap_x = 0, cap_y = -1, cap_de_d = 0, cap_vs_d = 0;
static std::vector<uint32_t> cap(640 * 480);
static void capture_edge() {
    int de = m->hdmi_de, vs = m->hdmi_vs;
    if (vs && !cap_vs_d) { if (cap_y >= 0 && cap_on) { cap_on = false; cap_done = true; } cap_y = cap_on ? 0 : -1; }
    if (cap_on && cap_y >= 0 && de) { if (cap_x < 640 && cap_y < 480) cap[cap_y * 640 + cap_x] = m->hdmi_r << 16 | m->hdmi_g << 8 | m->hdmi_b; cap_x++; }
    if (cap_on && cap_y >= 0 && !de && cap_de_d) { cap_x = 0; cap_y++; }
    cap_de_d = de; cap_vs_d = vs;
}
static int audio_peak = 0;                               // max |pcm| since the last audio_reset()
static bool audio_rec = false; static std::vector<int16_t> audio_l;   // HDMI samples (48 kHz) while audio_rec
// configuration-flash model on the bridge's pass-through pins (SPI mode 0): answers JEDEC ID 9F with 01 60 18
static int fl_bits = 0, fl_sck_d = 0, fl_cs_d = 1, fl_miso = 1; static uint8_t fl_cmd = 0; static long fl_frames = 0, fl_dummy_clks = 0;
static void flash_model() {
    int cs = m->flash_cs_n, sck = m->flash_sck;
    if (!m->flash_active) { fl_sck_d = sck; fl_cs_d = 1; return; }
    if (cs && sck && !fl_sck_d) fl_dummy_clks++;
    if (!cs && fl_cs_d) { fl_bits = 0; fl_cmd = 0; fl_frames++; fl_miso = 1; }
    if (!cs && sck && !fl_sck_d) { if (fl_bits < 8) fl_cmd = (fl_cmd << 1) | (m->flash_mosi & 1); fl_bits++; }
    if (!cs && !sck && fl_sck_d && fl_bits >= 8) {          // shift out on the falling edge
        static const uint8_t id[3] = {0x01, 0x60, 0x18};
        int k = fl_bits - 8, byte = k / 8, bit = 7 - k % 8;
        fl_miso = (fl_cmd == 0x9F && byte < 3) ? (id[byte] >> bit) & 1 : 1;
    }
    if (cs) fl_miso = 1;
    m->flash_miso = fl_miso;
    fl_sck_d = sck; fl_cs_d = cs;
}
static void audio_reset() { audio_peak = 0; }
static void step() {
    uint64_t n = std::min(std::min(std::min((t / H16 + 1) * H16, (t / H25 + 1) * H25), std::min((t / H100 + 1) * H100, (t / HBR + 1) * HBR)), (t / HBT + 1) * HBT);
#ifdef X16_TURBO
    n = std::min(n, (t / HF + 1) * HF);
#endif
    t = n;
    int c25_old = m->clk25, bt_old = m->bt_clk;
    m->clk16  = (t / H16) & 1 ? 0 : 1;
    m->clk25  = (t / H25) & 1 ? 0 : 1;
    m->clk100 = (t / H100) & 1 ? 0 : 1;
    m->clkbr  = (t / HBR) & 1 ? 0 : 1;
    m->bt_clk = (t / HBT) & 1 ? 0 : 1;
#ifdef X16_TURBO
    m->clkf   = (t / HF) & 1 ? 0 : 1;
#endif
    m->eval();
    flash_model();
    if (m->bt_clk && !bt_old) m->bt_d = bt_next();          // new byte after the rising edge
    if (m->clk25 && !c25_old && (cap_on || cap_y >= 0)) capture_edge();
    if (m->clk25 && !c25_old && m->pcm_clken) {
        int a = abs((int)(int16_t)m->pcm_l), b = abs((int)(int16_t)m->pcm_r);
        if (a > audio_peak) audio_peak = a;
        if (b > audio_peak) audio_peak = b;
        if (audio_rec) audio_l.push_back((int16_t)m->pcm_l);
    }
}
static void run_ns(double ns) { uint64_t end = t + (uint64_t)(ns / UNIT_NS); while (t < end) step(); }
static double now_s() { return t * UNIT_NS * 1e-9; }

// ---------------------------------------------------------------- SPI master, mode 0, 40 MHz
static double spi_half_ns = 12.5;                         // 40 MHz SCK (m65flash.py uses 20 MHz for 0x50)
static std::vector<uint8_t> spi(const std::vector<uint8_t> &tx) {
    std::vector<uint8_t> rx; rx.reserve(tx.size());
    m->rk_cs_n = 0; m->rk_sck = 0; run_ns(50);
    for (uint8_t b : tx) {
        uint8_t r = 0;
        for (int i = 7; i >= 0; i--) {
            m->rk_mosi = (b >> i) & 1; run_ns(spi_half_ns);
            m->rk_sck = 1; r = (r << 1) | (m->rk_miso & 1); run_ns(spi_half_ns);
            m->rk_sck = 0;
        }
        rx.push_back(r);
    }
    run_ns(12.5); m->rk_cs_n = 1; run_ns(100);
    return rx;
}
static std::vector<uint8_t> status() {
    std::vector<uint8_t> tx(2 + 152, 0); tx[0] = 0x01;
    auto r = spi(tx); r.erase(r.begin(), r.begin() + 2); return r;
}
static std::vector<uint8_t> status_long() {           // up to byte 219 (RAM peek, interface v5)
    std::vector<uint8_t> tx(2 + 220, 0); tx[0] = 0x01;
    auto r = spi(tx); r.erase(r.begin(), r.begin() + 2); return r;
}
static void input_frame(uint8_t ctrl) {
    std::vector<uint8_t> f = {0x30, ctrl, 0, 0};
    for (int i = 0; i < 9; i++) f.push_back(0);
    for (int i = 0; i < 4; i++) f.push_back(0xFF);
    spi(f);
}
// CORE_PUT: waits for a free mailbox slot (STATUS 61), then sends the frame
static int core_put(const std::vector<uint8_t> &payload) {
    for (int tries = 0; tries < 2000; tries++) {
        auto st = status();
        if (st[0] == 'M' && st[1] == 'e' && (st[61] & 15) != 0) {
            std::vector<uint8_t> f = {0x90, (uint8_t)(payload.size() >> 8), (uint8_t)payload.size()};
            f.insert(f.end(), payload.begin(), payload.end());
            spi(f);
            return tries;
        }
        run_ns(2000);
    }
    printf("  CORE_PUT: no free slot\n"); fails++; return -1;
}

// ---------------------------------------------------------------- SD service (m65io's job)
static std::vector<uint8_t> card;
static const char *sd_file = "HELLO.PRG";              // a file in the card's root (X16B_SD_FILE)
static unsigned long sd_reads = 0, sd_writes = 0;
static bool refuse_writes = false, refused_seen = false;
static std::vector<uint32_t> write_lbas;
// SD_WNAK (0x16, X16 interface v4): blocks matching nak_pred are refused with a NAK (as m65io's
// definitive refusals: read-only device, write error, outside the window, boot-signature guard)
static bool (*nak_pred)(uint32_t lba, const uint8_t *blk) = nullptr;
static unsigned naks = 0; static double nak_t = 0; static uint32_t nak_lba = 0; static int nak_seq = -1;
static bool sd_log = false;
static void sd_service() {
    auto st = status();
    if (st[0] != 'M' || st[1] != 'e') return;
    uint8_t flags = st[3];
    uint32_t lba = (uint32_t)st[5] << 24 | st[6] << 16 | st[7] << 8 | st[8];
    if (!(flags & 0x04)) nak_seq = -1;
    if ((flags & 0x01) && !(flags & 0x22)) {              // read pending, not yet answered (as m65io:
                                                          // a second SD_PUT would leave rd_ready set
                                                          // for the NEXT request = the old sector)
        if ((uint64_t)(lba + 1) * 512 > card.size()) { spi({0x13}); return; }
        std::vector<uint8_t> f = {0x10};
        f.insert(f.end(), card.begin() + (size_t)lba * 512, card.begin() + (size_t)lba * 512 + 512);
        spi(f); sd_reads++;
        if (sd_log || getenv("X16B_SDLOG")) printf("    SD read lba %u (t = %.4f s)\n", lba, now_s());
    } else if (flags & 0x04) {                            // write captured
        if (nak_seq == st[4]) { spi({0x16}); return; }   // the refused request again (an old bitstream
                                                          // ignores 0x16): refused for good, as m65io
        if (refuse_writes) { if (!refused_seen) { refused_seen = true; printf("    write lba %u REFUSED (never acked)\n", lba); } return; }
        std::vector<uint8_t> tx(2 + 512, 0); tx[0] = 0x11;
        auto r = spi(tx);
        if (nak_pred && nak_pred(lba, &r[2])) {
            spi({0x16});
            if (!naks || nak_lba != lba || now_s() - nak_t > 0.01)
                printf("    write lba %u REFUSED with SD_WNAK (t = %.4f s)\n", lba, now_s());
            if (!naks) nak_t = now_s();
            naks++; nak_lba = lba; nak_seq = st[4];
            return;
        }
        if ((uint64_t)(lba + 1) * 512 <= card.size()) memcpy(&card[(size_t)lba * 512], &r[2], 512);
        spi({0x12}); sd_writes++;
        write_lbas.push_back(lba);
        if (sd_log) printf("    SD write lba %u (t = %.4f s)\n", lba, now_s());
    }
}
// run with the SD service polling every 'poll_us'
static void run_service(double ns, double poll_us = 20) {
    uint64_t end = t + (uint64_t)(ns / UNIT_NS);
    while (t < end) { run_ns(poll_us * 1000); sd_service(); }
}

// ---------------------------------------------------------------- screen and keys
static int scr_to_ascii(uint8_t c) {
    c &= 0x7F;
    if (c == 0) return '@';
    if (c >= 1 && c <= 26) return 'A' + c - 1;
    if (c >= 0x20 && c <= 0x3F) return c;
    return '.';
}
static std::vector<std::string> screen(int cols = 80, int rows = 60) {
    std::vector<std::string> s;
    uint32_t base = (uint32_t)MAPBASE(R) << 9;
    for (int r = 0; r < rows; r++) {
        std::string line;
        for (int c = 0; c < cols; c++) line += (char)scr_to_ascii(vram_byte(R, base + (r * 128 + c) * 2));
        while (!line.empty() && line.back() == ' ') line.pop_back();
        s.push_back(line);
    }
    return s;
}
static int count(const std::vector<std::string> &s, const char *p) { int n = 0; for (auto &l : s) if (l.find(p) != std::string::npos) n++; return n; }
static bool count(const std::vector<std::string> &s, const char *p, int atleast) { return count(s, p) >= atleast; }
static void dump(const std::vector<std::string> &s) { for (auto &l : s) if (!l.empty()) printf("    |%s\n", l.c_str()); }

static int keynum(char ch, bool &shift) {               // IBM key numbers (x16 KERNAL / SMC)
    shift = false;
    const char *row1 = "`1234567890-=", *row2 = "QWERTYUIOP[]\\", *row3 = "ASDFGHJKL;'", *row4 = "ZXCVBNM,./";
    const char *shifted = "~!@#$%^&*()_+"; const char *p;
    if (ch >= 'a' && ch <= 'z') ch -= 32;
    if (ch == '\r' || ch == '\n') return 43;
    if (ch == ' ') return 61;
    if ((p = strchr(row1, ch))) return 1 + (p - row1);
    if ((p = strchr(shifted, ch))) { shift = true; return 1 + (p - shifted); }
    if (ch == '"') { shift = true; return 41; }
    if (ch == ':') { shift = true; return 40; }
    if ((p = strchr(row2, ch))) return 17 + (p - row2);
    if ((p = strchr(row3, ch))) return 31 + (p - row3);
    if ((p = strchr(row4, ch))) return 46 + (p - row4);
    return 0;
}
// one KEYS frame per character (press, release; with left shift around it), paced like a typist
static void type_text(const char *s) {
    for (; *s; s++) {
        bool sh; int k = keynum(*s, sh);
        if (!k) continue;
        std::vector<uint8_t> f = {0x02};
        if (sh) f.push_back(44);
        f.push_back(k);
        core_put(f);
        run_service(30e6);                                // the KERNAL scans the SMC once per frame
        std::vector<uint8_t> g = {0x02, (uint8_t)(k | 0x80)};
        if (sh) g.push_back(44 | 0x80);
        core_put(g);
        run_service(30e6);
    }
}
static bool wait_text(const char *p, int n, double max_s) {
    double end = now_s() + max_s;
    while (now_s() < end) { run_service(20e6); if (count(screen(), p) >= n) return true; }
    return false;
}

// sim/x16b/ramtest.asm assembled (acme 0.97, 254 bytes at $0400): banked RAM test, results at $0700
static const uint8_t ramtest[] = {
    0x78,0xA5,0x00,0x48,0xA2,0x07,0x9E,0x00,0x07,0xCA,0x10,0xFA,0x64,0x00,0x64,0x30,0x64,0x32,0xA9,0xA0,
    0x85,0x31,0xA9,0x10,0x85,0x33,0xA2,0x20,0xA0,0x00,0xB1,0x30,0x91,0x32,0xC8,0xD0,0xF9,0xE6,0x31,0xE6,
    0x33,0xCA,0xD0,0xF2,0x64,0x34,0xA5,0x34,0x85,0x00,0xA9,0xA0,0x85,0x31,0xA0,0x00,0x98,0x18,0x65,0x31,
    0x45,0x34,0x91,0x30,0xC8,0xD0,0xF5,0xE6,0x31,0xA5,0x31,0xC9,0xC0,0xD0,0xEB,0xE6,0x34,0xA5,0x34,0xC9,
    0x80,0xD0,0xDB,0xA9,0x80,0x85,0x34,0xA5,0x34,0x85,0x00,0xAD,0x00,0xA0,0xC9,0xA0,0xD0,0x21,0xAD,0x80,
    0xBF,0xC9,0xBF,0xD0,0x1A,0xA9,0x5A,0x8D,0x00,0xA0,0xAD,0x00,0xA0,0xC9,0xA0,0xD0,0x0E,0xA9,0xC3,0x8D,
    0x80,0xBF,0xAD,0x80,0xBF,0xC9,0xBF,0xD0,0x02,0x80,0x0F,0xEE,0x04,0x07,0xAD,0x04,0x07,0xC9,0x01,0xD0,
    0x05,0xA5,0x34,0x8D,0x05,0x07,0xE6,0x34,0xD0,0xC1,0x64,0x34,0xA5,0x34,0x85,0x00,0xA9,0xA0,0x85,0x31,
    0xA0,0x00,0x98,0x18,0x65,0x31,0x45,0x34,0xD1,0x30,0xD0,0x15,0xC8,0xD0,0xF3,0xE6,0x31,0xA5,0x31,0xC9,
    0xC0,0xD0,0xE9,0xE6,0x34,0xA5,0x34,0xC9,0x80,0xD0,0xD9,0x80,0x17,0xEE,0x00,0x07,0xD0,0x03,0xEE,0x01,
    0x07,0xAD,0x03,0x07,0xD0,0xDE,0xEE,0x03,0x07,0xA5,0x34,0x8D,0x02,0x07,0x80,0xD4,0x64,0x00,0xA9,0x10,
    0x85,0x31,0xA9,0xA0,0x85,0x33,0xA2,0x20,0xA0,0x00,0xB1,0x30,0x91,0x32,0xC8,0xD0,0xF9,0xE6,0x31,0xE6,
    0x33,0xCA,0xD0,0xF2,0x68,0x85,0x00,0xA9,0xA5,0x8D,0x06,0x07,0x58,0x60};

static void nv_preload_test() {
        printf("step 6b: NVRAM preload read by the KERNAL: invalid data -> rewritten, the saved profile -> kept\n");
    {
        std::vector<uint8_t> prof;                         // the profile the KERNAL writes itself (from a)
        auto boot_with = [&](const std::vector<uint8_t> &nv) {
            type_text("PRINT \"MARK\"\r"); run_service(100e6);    // the old screen must go first
            input_frame(0x01); run_service(20e6);
            std::vector<uint8_t> f = {0x06, 0x00}; f.insert(f.end(), nv.begin(), nv.end());
            core_put(f); core_put({0x07}); run_service(20e6);
            input_frame(0x00);
            double tr2 = now_s(); while (count(screen(), "MARK") && now_s() < tr2 + 2.0) run_service(20e6);
            wait_text("READY.", 1, 3.0); run_service(300e6);
            return status();
        };
        std::vector<uint8_t> junk(64, 0x55);
        auto a = boot_with(junk);
        prof.assign(a.begin() + 72, a.begin() + 136);
        bool rewrote = (a[60] & 0x04) && !std::equal(junk.begin(), junk.end(), a.begin() + 72);
        auto b = boot_with(prof);
        bool kept = !(b[60] & 0x04) && std::equal(prof.begin(), prof.end(), b.begin() + 72);
        printf("  junk preload: dirty %d, shadow = boot profile %d; profile preload: dirty %d, shadow = profile %d\n",
               (a[60] >> 2) & 1, (int)std::equal(prof.begin(), prof.end(), a.begin() + 72), (b[60] >> 2) & 1,
               (int)std::equal(prof.begin(), prof.end(), b.begin() + 72));
        check(rewrote, "control: a junk NVRAM preload is rejected by the KERNAL (rewritten, dirty)");
        check(kept, "the saved profile preloaded at core start is taken as it is (not rewritten)");
    }
}

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    const char *romf = getenv("X16B_ROM"), *sdf = getenv("X16B_SD");
    if (!romf || !sdf) { fprintf(stderr, "X16B_ROM and X16B_SD required\n"); return 2; }
    std::vector<uint8_t> rom;
    { FILE *f = fopen(romf, "rb"); if (!f) return 2; uint8_t b[65536]; size_t n; while ((n = fread(b, 1, sizeof b, f)) > 0) rom.insert(rom.end(), b, b + n); fclose(f); }
    { FILE *f = fopen(sdf, "rb"); if (!f) return 2; uint8_t b[65536]; size_t n; while ((n = fread(b, 1, sizeof b, f)) > 0) card.insert(card.end(), b, b + n); fclose(f); }
    if (getenv("X16B_SD_FILE")) sd_file = getenv("X16B_SD_FILE");
    printf("ROM %zu bytes, card %zu bytes, expected file %s\n", rom.size(), card.size(), sd_file);
    m = new Vx16_sys; R = m->rootp;
    m->rk_cs_n = 1; m->rk_sck = 0; m->rk_mosi = 0; m->sw_reset = 0;
    m->rst_async = 1; run_ns(1000); m->rst_async = 0; run_ns(20000);

    printf("step 1: ROM over the bridge (t = %.3f s)\n", now_s());
    auto st = status();
    printf("  STATUS 0..3 %02x %02x %02x %02x, 52 = %02x, 60..71:", st[0], st[1], st[2], st[3], st[52]);
    for (int i = 60; i < 72; i++) printf(" %02x", st[i]); printf("\n");
    check(st[0] == 'M' && st[1] == 'e' && st[52] == 5, "bridge answers, core id 5");
    check((st[60] & 0x30) == 0x30 && st[64] == 'X' && st[65] >= 3, "machine held: waiting for a ROM; X16 status v3+");
    const int ifver = st[65];
    const int caps = st[51];                             // STATUS 51: b7 valid, b0 Linux picture (interface v6)
    const bool has_lfb = !(caps & 0x80) || (caps & 0x01);
    printf("  STATUS 51 capabilities %02x (%s), interface version %d\n", caps,
           !(caps & 0x80) ? "not reported: an older bitstream" : (caps & 1) ? "Linux picture" : "no Linux picture", ifver);
    if (ifver >= 6) check((caps & 0xFE) == 0x80, "STATUS 51: b7 = 1 (valid), b6..b1 = 0");
    input_frame(0x01);                                    // hold the machine (as m65d at core start)
    core_put({0x04, 0x56, 0x34, 0x12, 0x05, 0x04, 0x12, 0x26});   // RTC: Fri 2026-12-04 12:34:56
    double t0 = now_s();
    int waits = 0;
    for (size_t a = 0; a < rom.size(); a += 2040) {
        size_t n = std::min<size_t>(2040, rom.size() - a);
        std::vector<uint8_t> f = {0x01, (uint8_t)(a >> 16), (uint8_t)(a >> 8), (uint8_t)a};
        f.insert(f.end(), rom.begin() + a, rom.begin() + a + n);
        waits += core_put(f) > 0;
    }
    run_ns(200000);
    st = status();
    uint32_t nb = (uint32_t)st[68] << 16 | st[69] << 8 | st[70];
    printf("  ROM sent in %.1f ms (%d frames waited for a slot); STATUS 60 = %02x, bytes %u, frames %u, dropped %u\n",
           (now_s() - t0) * 1e3, waits, st[60], nb, st[63], st[71]);
    check(nb == rom.size() && (st[60] & 0x08) && st[71] == 0, "ROM complete (all bytes written, none dropped)");
    input_frame(0x00);                                    // release: the machine boots

    printf("step 2: boot to READY\n");
    bool ready = wait_text("READY.", 1, 3.0);
    auto s = screen();
    printf("  t = %.3f s, SD reads %lu writes %lu\n", now_s(), sd_reads, sd_writes); dump(s);
    check(ready && count(s, "BASIC V2") >= 1, "banner and READY.");

    if (getenv("X16B_RAM")) {                            // banked RAM: size, distinct banks, unfitted banks
        const int nb = getenv("X16B_EXPECT_BANKS") ? atoi(getenv("X16B_EXPECT_BANKS")) : 128;
        printf("step M: banked RAM, %d banks expected (%dK HIGH RAM); banks %d-255 open bus as the emulator\n", nb, nb * 8, nb);
        char want[40]; snprintf(want, sizeof want, "%dK HIGH RAM", nb * 8);
        check(count(s, want) == 1, "the KERNAL's banner shows the expected banked RAM size");
        type_text("POKE 783,1:SYS $FF99:PRINT PEEK(780)\r");          // MEMTOP with carry set: A = banks
        run_service(300e6);
        auto sm = screen(); dump(sm);
        char wb[16]; snprintf(wb, sizeof wb, " %d", nb & 255);
        int nl = 0; for (auto &l : sm) if (l == wb) nl++;
        check(nl == 1, "MEMTOP (carry set) returns the bank count in A");
        auto halt = [&](int on) {
            core_put({0x09, (uint8_t)on});
            for (int i = 0; i < 100; i++) { run_ns(500000); if (((status()[60] & 0x80) != 0) == (on != 0)) break; }
        };
        halt(1);
        for (size_t a = 0; a < sizeof ramtest; a += 64) {
            std::vector<uint8_t> f = {0x08, 0x00, (uint8_t)((0x400 + a) >> 8), (uint8_t)(0x400 + a)};
            f.insert(f.end(), ramtest + a, ramtest + std::min(sizeof ramtest, a + 64)); core_put(f); run_ns(100000);
        }
        halt(0);
        type_text("CLS\r"); run_service(100e6);
        double t0m = now_s();
        type_text("SYS 1024\r");
        bool done = false;
        while (now_s() < t0m + 12.0) {
            run_service(100e6);
            if (R->SYSPATH(lowram)[0x706] == 0xA5 && count(screen(), "READY.", 2)) { done = true; break; }
        }
        auto L = [&](int i) { return (int)R->SYSPATH(lowram)[0x700 + i]; };
        printf("  ramtest after %.2f s: fitted errors %d (first bad bank %d, flag %d), unfitted banks failing %d (first %d), done %02x\n",
               now_s() - t0m, L(0) | L(1) << 8, L(2), L(3), L(4), L(5), L(6));
        check(done, "the RAM test ran to its end and BASIC is back at READY.");
        check(done && L(0) == 0 && L(1) == 0 && L(3) == 0, "banks 0..N-1: every byte holds its own pattern (banks distinct, 64-127 not aliased)");
        check(done && L(4) == 0, "banks N..255: open bus ($A0 / $BF) before and after a write; writes land nowhere");
        type_text("BANK 200:PRINT PEEK($A000);PEEK($BF80)\r"); run_service(300e6);
        type_text("BANK 1:POKE $A000,77:PRINT PEEK($A000)\r"); run_service(300e6);
        sm = screen(); dump(sm);
        check(count(sm, " 160  191") == 1, "BASIC: bank 200 reads open bus (160, 191)");
        check(count(sm, " 77") == 1, "BASIC: bank 1 keeps a POKE");
        printf("X16B SIM %s (%d failures)\n", fails ? "FAIL" : "PASS", fails);
        return fails ? 1 : 0;
    }
    if (getenv("X16B_INSERT")) {                         // the PC Insert key (IBM 75) on the X16's editor
        printf("step I: ABC, cursor left twice, Insert, then Shift+Backspace\n");
        type_text("ABC");
        auto key = [&](std::vector<uint8_t> dn) {
            std::vector<uint8_t> f = {0x02}; f.insert(f.end(), dn.begin(), dn.end()); core_put(f); run_service(30e6);
            std::vector<uint8_t> g = {0x02}; for (auto it = dn.rbegin(); it != dn.rend(); ++it) g.push_back(*it | 0x80);
            core_put(g); run_service(30e6);
        };
        key({79}); key({79});                               // cursor left x2 (on the B)
        key({75});                                          // Insert
        run_service(100e6);
        auto si = screen(); dump(si);
        check(count(si, "A BC"), "Insert (IBM 75) inserts a space at the cursor: A BC");
        key({44, 15});                                      // Shift+Backspace = INST as well
        run_service(100e6);
        si = screen(); dump(si);
        check(count(si, "A  BC"), "Shift+Backspace inserts too: A  BC");
        printf("X16B SIM %s (%d failures)\n", fails ? "FAIL" : "PASS", fails);
        return fails ? 1 : 0;
    }
    if (getenv("X16B_VRESET")) {                         // t3f: a machine reset must reset VERA too
        printf("step V: VERA left in a demo-like state (FX cache writes, DCSEL, layer 0 bitmap) and sound on, "
               "then a machine reset (INPUT ctrl b0, as m65ctl reset)\n");
        type_text("FMINIT:PSGINIT:FMINST 0,16:FMNOTE 0,$4A:PSGNOTE 0,$4A\r");
        run_service(200e6); audio_reset(); run_service(200e6);
        int before = audio_peak;
        printf("  sound before the reset: peak %d\n", before);
        check(before > 1000, "FM + PSG notes sound before the reset");
        type_text("POKE $9F2D,$07:POKE $9F29,$11:POKE $9F25,4:POKE $9F29,$40:POKE $9F2C,$03\r");
        run_service(300e6);
        printf("  VERA state set; screen now:\n"); dump(screen());
        input_frame(0x01); run_service(200e6); input_frame(0x00);
        bool ready = wait_text("READY.", 1, 3.0); run_service(200e6);
        auto sv = screen(); dump(sv);
        check(ready && count(sv, "BASIC V2"), "after the reset: banner and READY. on the screen");
        type_text("PRINT 6*7\r");
        check(wait_text(" 42", 1, 1.0), "a typed line executes: PRINT 6*7 -> 42");
        type_text("VPOKE 1,$E200,1\r"); run_service(200e6);
        sv = screen();
        check(sv.size() > 50 && !sv[50].empty() && sv[50][0] == 'A', "VPOKE 1,$E200,1 (screen row 50) shows A: the data port writes VRAM");
        audio_reset(); run_service(300e6);
        printf("  sound after the reset: peak %d\n", audio_peak);
        check(audio_peak < 64, "silent after the reset (FM and PSG notes stopped)");
        printf("X16B SIM %s (%d failures)\n", fails ? "FAIL" : "PASS", fails);
        return fails ? 1 : 0;
    }
    if (getenv("X16B_FLASH")) {                          // configuration-flash pass-through (bridge 0x50)
        printf("step F: JEDEC ID through the bridge's flash pass-through, as m65flash.py id\n");
        std::vector<uint8_t> f = {0x50, 0x00, 0x04, 0x9F, 0x00, 0x00, 0x00, 0x00, 0x00};
        spi_half_ns = 25.0; auto rx = spi(f); spi_half_ns = 12.5; run_ns(200000);
        printf("  answer bytes 5..8: %02x %02x %02x %02x; frames seen by the flash %ld, dummy clocks before %ld\n",
               rx[5], rx[6], rx[7], rx[8], fl_frames, fl_dummy_clks);
        check(rx[6] == 0x01 && rx[7] == 0x60 && rx[8] == 0x18, "JEDEC ID 01 60 18 read through the pass-through");
        check(m->flash_active == 0 && m->flash_cs_n == 1, "after the frame: flash released (CS# high, pins idle)");
        printf("X16B SIM %s (%d failures)\n", fails ? "FAIL" : "PASS", fails);
        return fails ? 1 : 0;
    }
    if (getenv("X16B_YMTONE")) {                         // YM rate conversion seen at the HDMI output
        printf("step Y: a YM2151 tone near 6.6 kHz (KC $4A = 440 Hz, MUL 15, one operator), the HDMI samples\n");
        auto halt = [&](int on) {
            core_put({0x09, (uint8_t)on});
            for (int i = 0; i < 100; i++) { run_ns(500000); if (((status()[60] & 0x80) != 0) == (on != 0)) break; }
        };
        auto ram = [&](uint32_t a, std::vector<uint8_t> d) {
            std::vector<uint8_t> f = {0x08, (uint8_t)(a >> 16), (uint8_t)(a >> 8), (uint8_t)a};
            f.insert(f.end(), d.begin(), d.end()); core_put(f); run_ns(100000);
        };
        // $0400: X = 0; wait while the YM is busy; $9F40 = table[X]; $9F41 = table[X+1]; X += 2; until X = 56; RTS
        std::vector<uint8_t> code = {0xA2, 0x00, 0x2C, 0x41, 0x9F, 0x30, 0xFB, 0xBD, 0x20, 0x04, 0x8D, 0x40, 0x9F,
                                     0xBD, 0x21, 0x04, 0x8D, 0x41, 0x9F, 0xE8, 0xE8, 0xE0, 0x38, 0xD0, 0xE9, 0x60};
        // channel 0: RL both + CON 7, KC $4A, KF 0; DT1/MUL: MUL 15 on all operators; TL 0 on M1, 127 on the others;
        // AR 31, D1R / D2R 0, D1L 0 / RR 15; key on M1 only
        std::vector<uint8_t> tab = {0x20, 0xC7, 0x28, 0x4A, 0x30, 0x00, 0x40, 0x0F, 0x48, 0x0F, 0x50, 0x0F, 0x58, 0x0F,
                                    0x60, 0x00, 0x68, 0x7F, 0x70, 0x7F, 0x78, 0x7F, 0x80, 0x1F, 0x88, 0x1F, 0x90, 0x1F,
                                    0x98, 0x1F, 0xA0, 0x00, 0xA8, 0x00, 0xB0, 0x00, 0xB8, 0x00, 0xC0, 0x00, 0xC8, 0x00,
                                    0xD0, 0x00, 0xD8, 0x00, 0xE0, 0x0F, 0xE8, 0x0F, 0xF0, 0x0F, 0xF8, 0x0F, 0x08, 0x08};
        halt(1); ram(0x0400, code); ram(0x0420, tab); halt(0);
        type_text("SYS 1024\r"); run_service(200e6);
        dump(screen());

        audio_l.clear(); audio_rec = true; run_service(500e6); audio_rec = false;
        size_t n = audio_l.size();
        auto dft = [&](double f) { double re = 0, im = 0; for (size_t k = 0; k < n; k++) { double w = 0.5 - 0.5 * cos(2 * M_PI * k / (n - 1));
            re += audio_l[k] * w * cos(2 * M_PI * f * k / 48000.0); im += audio_l[k] * w * sin(2 * M_PI * f * k / 48000.0); } return 10 * log10(re * re + im * im + 1e-9); };
        double fpk = 0, lpk = -1e9;
        for (double f = 6000; f < 7200; f += 2) { double l = dft(f); if (l > lpk) { lpk = l; fpk = f; } }
        for (double f = fpk - 2; f <= fpk + 2; f += 0.25) { double l = dft(f); if (l > lpk) { lpk = l; fpk = f; } }
        double fa = fabs(7102.3 - fpk), fb = 7102.3 + fpk, la = -1e9, lb = -1e9;
        for (double f = fa - 3; f <= fa + 3; f += 0.25) la = std::max(la, dft(f));
        for (double f = fb - 3; f <= fb + 3; f += 0.25) lb = std::max(lb, dft(f));
        printf("  %zu samples; tone %.1f Hz; folded lines %.1f Hz %+.1f dB, %.1f Hz %+.1f dB re tone\n", n, fpk, fa, la - lpk, fb, lb - lpk);
        check(n > 20000 && lpk > 100, "the YM tone reaches the HDMI output");
        check(la - lpk < -60 && lb - lpk < -60, "folded YM images below -60 dB (YM rate conversion band-limited)");
        printf("X16B SIM %s (%d failures)\n", fails ? "FAIL" : "PASS", fails);
        return fails ? 1 : 0;
    }
    if (getenv("X16B_NAK_ONLY")) {                       // t3e: refused blocks, SD_WNAK
        printf("step N: SAVEs with a refused block (SD_WNAK): the error, the card, then normal work "
               "without a reset (X16 interface v%d%s)\n", ifver, ifver >= 4 ? "" : ": NO SD_WNAK -- control");
        auto dump_card = [&](const char *env) {
            const char *fn = getenv(env); if (!fn) return;
            FILE *f = fopen(fn, "wb"); fwrite(card.data(), 1, card.size(), f); fclose(f);
            printf("  card written to %s\n", fn);
        };
        auto changed = [&](const std::vector<uint8_t> &before, const char *what) {
            size_t n = 0; printf("  sectors changed by %s:", what);
            for (size_t i = 0; i < card.size(); i += 512) if (memcmp(&card[i], &before[i], 512)) { n++; printf(" %zu", i / 512); }
            printf(" (%zu)\n", n);
        };
        // a SAVE with one refused block: READY within ~1 s, an error on the screen, never 00, OK
        auto refused_save = [&](const char *name, const char *what, bool last) {
            naks = 0; nak_seq = -1;
            type_text("CLS\r"); run_service(200e6);
            std::string cmd = std::string("SAVE\"") + name + "\"\r";
            type_text(cmd.c_str());
            double ts = now_s(), tready = -1;
            while (now_s() < ts + 6.0) { run_service(20e6); if (count(screen(), "READY.", 2)) { tready = now_s(); break; } }
            nak_pred = nullptr;
            auto sc = screen(); dump(sc);
            printf("  SAVE typed at t = %.3f s, refusal at %.3f s, READY at %.3f s\n", ts, nak_t, tready);
            if (tready < 0) {                            // where the CPU is (rom bank:PC, 16 samples)
                printf("  PC samples:");
                for (int k = 0; k < 16; k++) {
                    run_service(5e6);
                    int pc = -1; for (int q = 0; q < 200000 && pc < 0; q++) { step(); if (m->dbg_sync && m->dbg_ce) pc = m->dbg_addr; }
                    printf(" %02x:%04x", m->dbg_rom_bank, pc);
                }
                printf("\n"); fflush(stdout);
            }
            std::string w1 = std::string(what) + ": the block was refused with SD_WNAK";
            check(naks >= 1, w1.c_str());
            check(tready > 0 && tready - nak_t < 1.2, "READY within about a second of the refusal (no hang)");
            bool err = count(sc, "ERROR") || count(sc, "NOT PRESENT") || count(sc, "NOT READY");
            if (!last) check(err && !count(sc, "00, OK"), "SAVE shows an error, never 00, OK");
            else printf("  the SAVE's own status: %s (CMDR-DOS cannot know yet: its driver never reads a "
                        "data response; the next card access must fail)\n", err ? "an error" : "00, OK");
            return sc;
        };
        sd_log = true;
        std::vector<uint8_t> before = card;
        type_text("10 PRINT \"NAKTEST\"\r");
        if (!getenv("X16B_NAK_SKIP_A")) {
        printf("  (a) the program's data block refused\n");
        nak_pred = [](uint32_t, const uint8_t *b) {     // the program's block: load address $0801 + marker
            return naks == 0 && b[0] == 0x01 && b[1] == 0x08 && memmem(b, 512, "NAKTEST", 7) != nullptr;
        };
        refused_save("NK1.PRG", "(a) data block", false);
        changed(before, "the refused SAVE (a)");
        dump_card("X16B_NAK_OUT_A");
        printf("  without a reset: DOS\"$\"\n");
        type_text("CLS\r"); run_service(200e6);
        type_text("DOS\"$\"\r");
        bool dir = wait_text("FREE", 1, 4.0); run_service(100e6);
        auto sc = screen(); dump(sc);
        check(dir && count(sc, sd_file), "DOS\"$\" lists the card again (no reset)");
        }
        std::vector<std::string> sc;
        bool dir;
        printf("  (b) the SAVE's last write refused (the directory entry's final update)\n");
        before = card;
        nak_pred = [](uint32_t, const uint8_t *b) {     // a directory sector whose NK3.PRG entry has its size
            if (naks) return false;                      // (CMDR-DOS: a long name "NK3.PRG" + a synthetic
            static const uint8_t lfn[10] = {'N', 0, 'K', 0, '3', 0, '.', 0, 'P', 0};   // short name)
            for (int o = 0; o < 512; o += 32) {
                if (b[o + 11] != 0x0F || memcmp(b + o + 1, lfn, 10)) continue;
                for (int q = o + 32; q < 512; q += 32)   // the short entry after the long-name entries
                    if (b[q + 11] != 0x0F) return b[q] != 0xE5 && (b[q + 28] | b[q + 29] | b[q + 30] | b[q + 31]);
            }
            return false;
        };
        refused_save("NK3.PRG", "(b) last write", true);
        changed(before, "the refused SAVE (b)");
        printf("  the next command that touches the card: DOS\"$\" must fail\n");
        type_text("CLS\r"); run_service(200e6);
        type_text("DOS\"$\"\r");
        double tq = now_s(); wait_text("READY.", 2, 4.0); run_service(100e6);
        sc = screen(); dump(sc);
        printf("  (READY after %.2f s)\n", now_s() - tq);
        bool nolist = !count(sc, "FREE");
        type_text("DOS\r"); wait_text("READY.", 3, 2.0); run_service(100e6);   // the drive status
        sc = screen(); dump(sc);
        check(nolist && !count(sc, "00, OK") && (count(sc, "ERROR") || count(sc, "NOT READY")),
              "the next DOS\"$\" fails (no listing) and the drive status is an error: not lost silently");
        printf("  without a reset: DOS\"$\", a normal SAVE, LOAD, LIST, scratch the broken files\n");
        type_text("CLS\r"); run_service(200e6);
        type_text("DOS\"$\"\r");
        dir = wait_text("FREE", 1, 4.0); run_service(100e6);
        sc = screen(); dump(sc);
        check(dir && count(sc, sd_file), "DOS\"$\" lists the card again (no reset)");
        type_text("CLS\r"); run_service(200e6);
        type_text("10 PRINT \"SECOND SAVE\"\r");
        unsigned long w0 = sd_writes;
        type_text("SAVE\"NK2.PRG\"\r"); wait_text("READY.", 2, 4.0); run_service(100e6);
        sc = screen(); dump(sc);
        check(sd_writes > w0 && count(sc, "00, OK"), "a normal SAVE afterwards: writes served, 00, OK");
        type_text("CLS\r"); run_service(200e6);
        type_text("NEW\r"); wait_text("READY.", 2, 1.0);
        type_text("LOAD\"NK2.PRG\"\r"); wait_text("READY.", 3, 3.0);
        type_text("LIST\r");
        bool listed = wait_text("10 PRINT \"SECOND SAVE\"", 1, 2.0);
        check(listed, "LOAD\"NK2.PRG\", LIST: the saved line");
        dump_card("X16B_NAK_OUT_B");
        type_text("CLS\r"); run_service(200e6);
        type_text("DOS\"S:NK1.PRG\"\r"); wait_text("READY.", 2, 3.0);
        type_text("DOS\"S:NK3.PRG\"\r"); wait_text("READY.", 3, 3.0);
        type_text("DOS\"$\"\r"); wait_text("FREE", 1, 4.0); run_service(100e6);
        sc = screen(); dump(sc);
        check(count(sc, "\"NK2.PRG\"") && !count(sc, "\"NK1.PRG\"") && !count(sc, "\"NK3.PRG\""), "after scratching NK1 / NK3: NK2.PRG listed, they are gone");
        dump_card("X16B_NAK_OUT_C");
        printf("X16B SIM %s (%d failures)\n", fails ? "FAIL" : "PASS", fails);
        return fails ? 1 : 0;
    }
    if (getenv("X16B_PEEK")) {                           // interface v5: mailbox 0A PEEK, STATUS 152..219
        printf("step P: RAM peek from the low-RAM shadow (mailbox 0A, STATUS 152..219)\n");
        auto peek = [&](uint16_t a, double max_ms = 20) {
            uint8_t c0 = status_long()[154];
            core_put({0x0A, (uint8_t)(a >> 8), (uint8_t)a});
            double end = now_s() + max_ms / 1e3;
            while (now_s() < end) {
                run_service(50e3);
                auto st2 = status_long();
                if (st2[154] == (uint8_t)(c0 + 1) && (st2[152] << 8 | st2[153]) == a) {
                    auto st3 = status_long();          // as the daemon: two equal frames
                    if (std::equal(st2.begin() + 152, st2.begin() + 220, st3.begin() + 152))
                        return std::vector<uint8_t>(st2.begin() + 156, st2.begin() + 220);
                }
            }
            printf("  peek %04x: no answer\n", a); return std::vector<uint8_t>();
        };
        auto real = [&](uint16_t a) {                    // sys/'s own RAM (the bench may look inside)
            std::vector<uint8_t> v; for (int i = 0; i < 64; i++) { int x = a + i; v.push_back(x < 0x9F00 ? R->SYSPATH(lowram)[x] : 0); } return v;
        };
        check(ifver >= 5, "X16 interface version 5 (RAM peek)");
        auto p1 = peek(0x037B);
        printf("  at READY: blnsw ($037B) = %02x\n", p1.empty() ? 0xEE : p1[0]);
        check(!p1.empty() && p1[0] == 0, "at READY the editor waits for a line: blnsw = 0");
        type_text("POKE 1024,77:POKE 1087,99\r"); wait_text("READY.", 2, 1.0);
        auto p2 = peek(0x0400);
        check(p2.size() == 64 && p2[0] == 77 && p2[63] == 99 && p2 == real(0x0400), "CPU writes: POKE 1024,77 / 1087,99 seen, = sys/'s RAM");
        type_text("10 PRINT \"PEEKTEST\"\r"); run_service(100e6);
        auto p3 = peek(0x0801);
        check(p3.size() == 64 && p3 == real(0x0801) && memmem(p3.data(), 64, "PEEKTEST", 8), "the BASIC line at $0801 (= sys/'s RAM)");
        core_put({0x09, 0x01});
        auto st4 = status(); for (int i = 0; i < 20 && !(st4[60] & 0x80); i++) { run_service(5e6); st4 = status(); }
        check(st4[60] & 0x80, "CPU halted (STATUS 60 b7) for the RAM_WRITE");
        core_put({0x08, 0x00, 0x05, 0x00, 0xAB, 0xCD, 0xEF}); run_service(2e6);
        core_put({0x09, 0x00}); run_service(5e6);
        auto p4 = peek(0x0500);
        check(p4.size() == 64 && p4[0] == 0xAB && p4[1] == 0xCD && p4[2] == 0xEF && p4 == real(0x0500), "RAM_WRITE port (halted): AB CD EF at $0500 seen");
        auto p5 = peek(0x9EF0);
        bool tail0 = p5.size() == 64; for (int i = 16; i < 64 && tail0; i++) tail0 = p5[i] == 0;
        check(tail0 && std::equal(p5.begin(), p5.begin() + 16, real(0x9EF0).begin()), "$9EF0: 16 RAM bytes, then 0 from $9F00 on");
        type_text("20 A=A+1:POKE 1024,A AND 255:GOTO 20\r");
        type_text("RUN 20\r"); run_service(300e6);
        auto q1 = peek(0x037B), q2 = peek(0x0400); run_service(50e6); auto q3 = peek(0x0400);
        printf("  running: blnsw %02x, $0400 %02x then %02x\n", q1.empty() ? 0xEE : q1[0], q2.empty() ? 0xEE : q2[0], q3.empty() ? 0xEE : q3[0]);
        check(!q1.empty() && q1[0] != 0, "while a program runs: blnsw != 0");
        check(!q2.empty() && !q3.empty() && q2[0] != q3[0], "the program counts on while peeked (live values, machine not disturbed)");
        uint32_t big = 0; for (int i = 0; i < 20; i++) { auto q = peek(0x0400); if (q.empty()) big++; }
        st4 = status();
        check(big == 0 && !(st4[60] & 0x90), "20 peeks in a row answered; the CPU never halted, no reset");
        printf("X16B SIM %s (%d failures)\n", fails ? "FAIL" : "PASS", fails);
        return fails ? 1 : 0;
    }
    if (getenv("X16B_NV_ONLY")) { nv_preload_test(); printf("X16B SIM %s (%d failures)\n", fails ? "FAIL" : "PASS", fails); return fails ? 1 : 0; }
    if (getenv("X16B_REFUSE_ONLY")) {                    // a write the daemon refuses, right after READY
        printf("step R2: SAVE with every write refused (never acked), then a machine reset\n");
        refuse_writes = true;
        type_text("10 PRINT 1\r");
        type_text("SAVE\"RF.PRG\"\r");
        double wait = getenv("X16B_REFUSE_WAIT") ? atof(getenv("X16B_REFUSE_WAIT")) : 3.0;
        double t0r = now_s();
        while (now_s() < t0r + wait && !count(screen(), "READY.", 2)) run_service(200e6);
        auto sr = screen(); dump(sr);
        printf("  %.1f s after SAVE\n", now_s() - t0r);
        bool err = count(sr, "ERROR") || (count(sr, ",") && !count(sr, "00, OK"));
        check(refused_seen && err && !count(sr, "00, OK"), "refused write: the X16 reports an error, never 00, OK");
        refuse_writes = false;
        input_frame(0x01); run_service(200e6); input_frame(0x00);
        double tr = now_s(); while (count(screen(), "RF.PRG") && now_s() < tr + 2.0) run_service(20e6);
        wait_text("READY.", 1, 3.0);
        type_text("DOS\"$\"\r");
        bool again = wait_text(sd_file, 1, 4.0);
        dump(screen());
        check(again, "after the machine reset the X16 reads its card again");
        printf("X16B SIM %s (%d failures)\n", fails ? "FAIL" : "PASS", fails);
        return fails ? 1 : 0;
    }
    if (getenv("X16B_RESET_EARLY")) {                    // diagnosis: the reset right after READY
        printf("step R: reset right after READY, PC samples\n");
        double rus = getenv("X16B_RESET_US") ? atof(getenv("X16B_RESET_US")) : 200000;
        input_frame(0x01); run_ns(rus * 1000);
        printf("  in reset (%.0f us): machine_reset_out %d\n", rus, m->machine_reset_out);
        input_frame(0x00);
        {   // opcode fetches until the first one in $0400-$9EFF (user RAM): the path into the crash
            std::deque<std::pair<int,int>> ring; uint64_t lim = t + (uint64_t)(2.0e9 / UNIT_NS); int last = -1;
            unsigned long n = 0;
            // the CPU's state just before and after the release (clk16 edges with ready, or rst edges)
            #define CPU(x) R->CPUPATH(x)
            int lines = 0, prst = -1;
            uint64_t t_in = t;
            while (t < lim && lines < 70) {
                int c16 = m->clk16; step();
                if (!c16 && m->clk16) {
                    int rst = R->x16_board__DOT__sys__DOT__rst, ce = m->dbg_ce;
                    if ((ce && !m->machine_reset_out) || rst != prst || (t - t_in) < 200) {
                        if (ce || rst != prst)
                            printf("    rst %d ce %d t %d ir %02x resp %d intg %d nmig %d vec %02x p %02x a %04x sync %d irq_n %d\n",
                               rst, ce, CPU(timing__DOT__t), CPU(ir_reg__DOT__register_out), CPU(interrupt_control__DOT__resp),
                               CPU(intg), CPU(interrupt_control__DOT__nmig), CPU(interrupt_control__DOT__vector_lo), CPU(reg_p),
                               m->dbg_addr, m->dbg_sync, CPU(interrupt_control__DOT__intp)), lines++;
                        prst = rst;
                    }
                }
                if (!m->machine_reset_out && lines == 0) { }
            }
            while (m->machine_reset_out && t < lim) step();
            printf("  released at t = %.4f s\n", now_s());
            while (t < lim) {
                step();
                if (m->clk16 && m->dbg_sync && m->dbg_ce && (int)m->dbg_addr != last) {
                    last = m->dbg_addr; n++;
                    ring.push_back({last, m->dbg_rom_bank}); if (ring.size() > 3000) ring.pop_front();
                    if (n > 1 && last >= 0x0400 && last < 0x9F00) break;
                }
                if ((t % 4000000) == 0) sd_service();
            }
            printf("  %lu fetches; last 3000 before the first fetch in user RAM (bank:addr):\n", n);
            int k = 0; for (auto &e : ring) printf("%s%02x:%04x", (k++ % 12) ? " " : "\n   ", e.second, e.first);
            printf("\n");
        }
        for (int i = 0; i < 30; i++) {
            run_service(100e6);
            int pc = -1; for (int k = 0; k < 20000 && pc < 0; k++) { step(); if (m->dbg_sync && m->dbg_ce) pc = m->dbg_addr; }
            printf("  t+%.1f s: PC %04x rom bank %d reset %d\n", (i + 1) * 0.1, pc, m->dbg_rom_bank, m->machine_reset_out);
            if (i == 9 || i == 29) dump(screen());
        }
        return 0;
    }
    printf("step 3: PRINT 6*7 typed through KEYS frames\n");
    type_text("PRINT 6*7\r");
    bool ok42 = wait_text(" 42", 1, 1.0);
    check(ok42, "PRINT 6*7 -> 42");

    if (getenv("X16B_DS")) {
        printf("step 3b: PRINT DS$\n");
        type_text("PRINT DS$\r");
        wait_text("READY.", 3, 1.0);
        dump(screen());
    }
    printf("step 4: DOS\"$\" from the card image\n");
    type_text("DOS\"$\"\r");
    bool dir = wait_text(sd_file, 1, 4.0);
    s = screen(); dump(s);
    printf("  t = %.3f s, SD reads %lu writes %lu\n", now_s(), sd_reads, sd_writes);
    check(dir, "directory lists the card's file (X16B_SD_FILE)");

    if (getenv("X16B_CFG")) {                            // x16c816: CONFIG (mailbox 0B), STATUS 140 / 141, CPU select
        printf("step C: CONFIG: CPU select through the bridge (takes effect at a machine reset), STATUS 140 / 141\n");
        auto cpuq = [&](const char *tag) {                // the ROM's report: has_machine_property(0), carry -> "Q 1"
            int before = count(screen(), "Q 1") + count(screen(), "Q 0");
            type_text("POKE780,17:POKE781,0:SYS65195:PRINT\"Q\"PEEK(783)AND1\r");
            double end = now_s() + 2.0; int r = -1;
            while (now_s() < end && r < 0) {
                run_service(20e6); auto sc = screen();
                if (count(sc, "Q 1") + count(sc, "Q 0") > before) r = count(sc, "Q 1") > 0 && count(sc, "Q 1") + count(sc, "Q 0") > before ? -2 : -2;
                if (r == -2) { // the newest result line decides
                    for (int i = (int)sc.size() - 1; i >= 0; i--) if (sc[i] == "Q 1" || sc[i] == "Q 0") { r = sc[i] == "Q 1"; break; }
                }
            }
            printf("  %s: the ROM reports %s\n", tag, r == 1 ? "a 65C816 (Q 1)" : r == 0 ? "a 65C02 (Q 0)" : "nothing");
            wait_text("READY.", 1, 0.5);
            return r;
        };
        auto reset_machine = [&]() {
            input_frame(0x01); run_ns(2e6); input_frame(0x00);
            for (int i = 0; i < 60 && m->machine_reset_out; i++) run_service(1e6);
            run_service(900e6);                            // banner and READY again
        };
        auto st = status();
        printf("  STATUS 140 = %02x, 141 = %02x\n", st[140], st[141]);
        check((st[141] & 0x40) && !(st[141] & 0x10), "141: b6 = CPU816 option present, b4 = 0 (65C02 runs after configuration)");
        check(cpuq("select 0 at configuration") == 0, "65C02 runs after configuration");
        core_put({0x0B, 0x10}); run_service(2e6);
        st = status();
        printf("  after CONFIG 10: STATUS 140 = %02x, 141 = %02x\n", st[140], st[141]);
        check(st[140] == 0x10 && !(st[141] & 0x10), "140 echoes 10; 141 b4 still 0 (no change before a reset)");
        check(cpuq("select 1, no reset yet") == 0, "the 65C02 still runs");
        reset_machine();
        st = status();
        printf("  after the reset: STATUS 141 = %02x\n", st[141]);
        check(st[141] & 0x10, "141 b4 = 1: the 65C816 runs");
        check(count(screen(), "READY.") >= 1, "banner + READY after the reset");
        check(cpuq("select 1 after the reset") == 1, "the ROM reports a 65C816");
        core_put({0x0B, 0x00}); run_service(2e6);
        reset_machine();
        st = status();
        check(!(st[141] & 0x10), "CONFIG 00 + reset: 141 b4 = 0");
        check(cpuq("select 0 after the reset") == 0, "the ROM reports a 65C02 again");
#ifdef X16_TURBO
        printf("step T: CONFIG speed: STATUS 141 b1:0 in effect, cleared by a machine reset\n");
        check((st[141] & 0x80) && (st[141] & 3) == 0, "141: b7 = turbo option present, speed 0 after the reset");
        core_put({0x0B, 0x02}); run_service(5e6);
        st = status();
        printf("  after CONFIG 02: STATUS 140 = %02x, 141 = %02x\n", st[140], st[141]);
        check((st[141] & 3) == 2, "141 b1:0 = 2 (24 MHz in effect)");
        type_text("PRINT 6*7\r");
        check(wait_text(" 42", 2, 1.0), "PRINT 6*7 -> 42 at 24 MHz");
        reset_machine();
        st = status();
        printf("  after the reset: STATUS 140 = %02x, 141 = %02x\n", st[140], st[141]);
        check((st[141] & 3) == 0, "a machine reset clears the speed (8 MHz)");
#endif
        printf("X16B SIM %s (%d failures)\n", fails ? "FAIL" : "PASS", fails);
        return fails ? 1 : 0;
    }
    bool fast = getenv("X16B_FAST") != nullptr;        // only the top-3d steps after READY (pads, x16prg, NMI, picture)
    if (!fast) {
    printf("step 4b: SAVE from the X16 (CMDR-DOS writes through the bridge), NEW, LOAD, LIST\n");
    {
        std::vector<uint8_t> before = card;
        unsigned long w0 = sd_writes;
        type_text("10 PRINT \"SAVED OK\"\r");
        type_text("SAVE\"WT1.PRG\"\r");
        wait_text("READY.", 6, 3.0);
        unsigned long nw = sd_writes - w0;
        // the X16's file must be in the card image the bench keeps (= what m65io writes)
        size_t changed = 0; for (size_t i = 0; i < card.size(); i += 512) changed += memcmp(&card[i], &before[i], 512) != 0;
        printf("  %lu sector writes reached the bench, %zu sectors changed, LBAs:", nw, changed);
        for (size_t i = write_lbas.size() - nw; i < write_lbas.size(); i++) printf(" %u", write_lbas[i]); printf("\n");
        check(nw > 0 && changed > 0, "SAVE: the writes reach the bridge (and the card)");
        type_text("NEW\r"); wait_text("READY.", 7, 1.0);
        type_text("LOAD\"WT1.PRG\"\r"); wait_text("READY.", 8, 3.0);
        type_text("LIST\r");
        bool listed = wait_text("10 PRINT \"SAVED OK\"", 2, 2.0);
        auto sc = screen(); dump(sc);
        check(listed, "NEW, LOAD\"WT1.PRG\", LIST shows the saved line");
        // a file larger than one cluster (BSAVE of $0400-$9EFF = 39,680 bytes: > 32 KB), a directory,
        // a rename, a delete; the image is checked after a machine reset and by the bench afterwards
        printf("  BSAVE of $0400-$9EFF (39,680 bytes), DOS MD / R / S\n");
        {
            FILE *f = fopen(getenv("X16B_SNAP") ? getenv("X16B_SNAP") : "/dev/null", "wb");
            if (f) { for (int a = 0x400; a < 0x9F00; a++) fputc(R->SYSPATH(lowram)[a], f); fclose(f); }
        }
        unsigned long w1 = sd_writes;
        type_text("BSAVE\"BIG.BIN\",8,0,$0400,$9F00\r"); wait_text("READY.", 9, 6.0);
        type_text("BVERIFY\"BIG.BIN\",8,0,$0400\r"); wait_text("READY.", 10, 6.0);
        sc = screen(); dump(sc);
        check(!count(sc, "ERROR") && sd_writes - w1 >= 78, "BSAVE 39,680 bytes (>= 78 sector writes) and BVERIFY without error");
        type_text("DOS\"MD:TESTDIR\"\r"); wait_text("READY.", 11, 3.0);
        type_text("DOS\"R:WT2.PRG=WT1.PRG\"\r"); wait_text("READY.", 12, 3.0);
        type_text("SAVE\"DEL.PRG\"\r"); wait_text("READY.", 13, 3.0);
        type_text("DOS\"S:DEL.PRG\"\r"); wait_text("READY.", 14, 3.0);
        printf("  machine reset, then DOS\"$\" and LOAD\"WT2.PRG\"\n");
        input_frame(0x01); run_service(200e6); input_frame(0x00);
        double tr = now_s();
        while (count(screen(), "SAVED OK") && now_s() < tr + 2.0) run_service(20e6);
        wait_text("READY.", 1, 3.0);
        type_text("DOS\"$\"\r"); wait_text("FREE", 1, 4.0); run_service(100e6);
        sc = screen(); dump(sc);
        check(count(sc, "TESTDIR") && count(sc, "WT2.PRG") && count(sc, "BIG.BIN") && !count(sc, "WT1.PRG") && !count(sc, "DEL.PRG"),
              "after the reset: TESTDIR, WT2.PRG, BIG.BIN listed; WT1.PRG (renamed) and DEL.PRG (deleted) gone");
        type_text("LOAD\"WT2.PRG\"\r"); wait_text("READY.", 3, 3.0);
        type_text("LIST\r");
        check(wait_text("10 PRINT \"SAVED OK\"", 1, 2.0), "LOAD\"WT2.PRG\" after the reset: the saved line");
        type_text("DOS\"CD:TESTDIR\"\r"); run_service(300e6);
        type_text("DOS\"CD:/\"\r"); run_service(300e6);
        sc = screen();
        check(!count(sc, "FILE NOT FOUND"), "DOS\"CD:TESTDIR\": the directory exists");
        if (getenv("X16B_SD_OUT")) {                     // the card as the bench (= m65io) holds it
            FILE *f = fopen(getenv("X16B_SD_OUT"), "wb");
            for (size_t i = 0; i < card.size(); i += 512) {
                bool z = true; for (int k = 0; k < 512 && z; k++) z = !card[i + k];
                if (z) fseek(f, 512, SEEK_CUR); else fwrite(&card[i], 1, 512, f);
            }
            fseek(f, card.size() - 1, SEEK_SET); fputc(card.back(), f); fclose(f);
        }
        if (getenv("X16B_REFUSE")) {
            printf("step 4c: a refused write: the X16 must not be told OK\n");
            refuse_writes = true;
            type_text("SAVE\"WT3.PRG\"\r");            // a new name: a write must happen
            wait_text("READY.", 10, 4.0);
            sc = screen(); dump(sc);
            bool err = count(sc, "ERROR") || count(sc, "?");
            check(refused_seen && err, "refused write: the X16 reports an error, never OK");
            refuse_writes = false;
            printf("  machine reset: the refused write is dropped, the card answers again\n");
            input_frame(0x01); run_service(200e6); input_frame(0x00);
            wait_text("READY.", 1, 3.0);
            type_text("DOS\"$\"\r");
            bool again = wait_text("WT2.PRG", 1, 4.0);
            dump(screen());
            check(again, "after the reset the X16 reads its card again (DOS\"$\")");
        }
    }

    }   // !fast
    bool padsnv = true;                                   // sys/ c45831e: pad and NVRAM ports
    printf("step 5: machine reset (ctrl b0 0.2 s, as m65ctl reset) while a BASIC loop runs: cold start, the ROM stays\n");
    type_text("FOR I=0 TO 1E9:NEXT\r");                 // a running program (the reset must not land in BRK)
    run_service(100e6);
    input_frame(0x01); run_service(200e6); input_frame(0x00);    // 0.2 s, as m65d's reset
    run_ns(200000);
    st = status(); nb = (uint32_t)st[68] << 16 | st[69] << 8 | st[70];
    printf("  STATUS 60 = %02x, ROM bytes %u\n", st[60], nb);
    check((st[60] & 0x08) && !(st[60] & 0x30) && nb == rom.size(), "after the reset: ROM valid (b3), not waiting (b5), bytes 262144");
    double tr = now_s();                                  // the old screen (directory) must go first
    while (count(screen(), sd_file) && now_s() < tr + 2.0) run_service(20e6);
    bool cleared = !count(screen(), sd_file);
    bool ready2 = cleared && wait_text("BASIC BYTES FREE", 1, 3.0) && wait_text("READY.", 1, 1.0);
    printf("  screen cleared after %.3f s\n", now_s() - tr);
    check(ready2, "banner and READY. again (the machine restarted with its ROM)");

    printf("step 6: NVRAM shadow (STATUS 72..135), dirty flag, NV_CLEAR%s\n", padsnv ? ", NV_WRITE preload" : "");
    auto a1 = status(), a2 = status();
    bool same = std::equal(a1.begin() + 72, a1.begin() + 136, a2.begin() + 72);
    printf("  NVRAM:"); for (int i = 72; i < 136; i++) printf("%s%02x", (i - 72) % 16 ? " " : "\n    ", a1[i]); printf("\n");
    check(same, "shadow read twice: equal");
    printf("  dirty before NV_CLEAR: %d\n", (a1[60] >> 2) & 1);
    core_put({0x07}); run_ns(100000);
    check(!(status()[60] & 0x04), "NV_CLEAR: dirty flag 0");
    if (padsnv) {
        std::vector<uint8_t> f = {0x06, 0x00};
        for (int i = 0; i < 64; i++) f.push_back((uint8_t)(0xA0 ^ i * 7));
        core_put(f); run_ns(200000);
        auto b = status(); bool okw = true;
        for (int i = 0; i < 64; i++) okw &= b[72 + i] == (uint8_t)(0xA0 ^ i * 7);
        check(okw && !(b[60] & 0x04), "NV_WRITE 64 bytes: read back in the shadow, not dirty");
        if (!fast) nv_preload_test();
        printf("step 7: pads: PADS frame (pad 1: A + Up), PRINT JOY(1); no pad -> JOY(1) = -1\n");
        core_put({0x05, 0x01, (uint8_t)(1 << 4), (uint8_t)(1 << 0), 0, 0, 0, 0, 0, 0});   // Up (bit 4), A (bit 8)
        run_service(50e6);
        type_text("PRINT JOY(1)\r");
        run_service(300e6);
        auto sj = screen(); dump(sj);
        check(count(sj, " 2056"), "JOY(1) = 2056 (A = $0800 + Up = $0008 pressed on pad 1)");
        core_put({0x05, 0x00, 0, 0, 0, 0, 0, 0, 0, 0});
        run_service(50e6);
        type_text("PRINT JOY(1)\r");
        run_service(300e6);
        sj = screen(); dump(sj);
        check(count(sj, "-1"), "no pad (present 0): JOY(1) = -1");
    }

    printf("step 7b: x16prg: a BASIC program and a machine-language routine written into RAM with the CPU halted\n");
    {
        auto halt = [&](int on) {                         // the CPU may sit in WAI until the next IRQ (<= 1 frame)
            core_put({0x09, (uint8_t)on});
            for (int i = 0; i < 100; i++) { run_ns(500000); if (((status()[60] & 0x80) != 0) == (on != 0)) break; }
            return (status()[60] & 0x80) != 0;
        };
        auto ram = [&](uint32_t a, std::vector<uint8_t> d) {
            std::vector<uint8_t> f = {0x08, (uint8_t)(a >> 16), (uint8_t)(a >> 8), (uint8_t)a};
            f.insert(f.end(), d.begin(), d.end()); core_put(f); run_ns(100000);
        };
        type_text("NEW\r"); run_service(100e6);
        bool h = halt(1);
        // 10 PRINT 6*7 (tokenised: PRINT $99, '*' $AC), end of program $080C; VARTAB/ARYTAB/STREND = $080C
        ram(0x0801, {0x0A, 0x08, 0x0A, 0x00, 0x99, 0x36, 0xAC, 0x37, 0x00, 0x00, 0x00});
        ram(0x03E1, {0x0C, 0x08, 0x0C, 0x08, 0x0C, 0x08});
        // LDA #'#' : JSR $FFD2 x3 : RTS at $0400
        ram(0x0400, {0xA9, 0x23, 0x20, 0xD2, 0xFF, 0x20, 0xD2, 0xFF, 0x20, 0xD2, 0xFF, 0x60});
        ram(0x10000 + 5 * 0x2000, {0x5A});                 // banked RAM bank 5, $A000 = $5A
        bool h2 = !halt(0);
        check(h && h2, "HALT: STATUS 60 b7 set while halted, clear after the release");
        type_text("RUN\r"); run_service(300e6);
        type_text("SYS 1024\r"); run_service(300e6);
        type_text("BANK 5:PRINT PEEK($A000)\r"); run_service(300e6);   // BANK: PEEK's RAM bank in X16 BASIC
        auto sp = screen(); dump(sp);
        int n42 = count(sp, " 42");
        check(n42 >= 1, "the loaded BASIC program RUNs: 42");
        check(count(sp, "###"), "the loaded machine-language routine runs (SYS 1024): ###");
        check(count(sp, " 90"), "banked RAM written: bank 5 $A000 = 90");
        printf("  control: RAM_WRITE without a halt is ignored\n");
        type_text("NEW\r"); run_service(100e6);
        ram(0x0801, {0x0A, 0x08, 0x14, 0x00, 0x99, 0x36, 0xAC, 0x37, 0x00, 0x00, 0x00});
        type_text("LIST\r"); run_service(300e6);
        sp = screen();
        check(!count(sp, "20 PRINT"), "control: without the halt nothing is written (LIST shows no line 20)");
    }

    printf("step 7c: the NMI button (INPUT ctrl b1): a program's NMI vector runs\n");
    {
        // NMINV ($0318/$0319 in R49 KERNAL RAM vectors): point it at a routine that prints '!' and returns
        // through the KERNAL's NMI exit; simplest check: the routine INCs a byte at $0500 and RTIs
        auto halt = [&](int on) {
            core_put({0x09, (uint8_t)on});
            for (int i = 0; i < 100; i++) { run_ns(500000); if (((status()[60] & 0x80) != 0) == (on != 0)) break; }
        };
        auto ram = [&](uint32_t a, std::vector<uint8_t> d) {
            std::vector<uint8_t> f = {0x08, (uint8_t)(a >> 16), (uint8_t)(a >> 8), (uint8_t)a};
            f.insert(f.end(), d.begin(), d.end()); core_put(f); run_ns(100000);
        };
        halt(1);
        uint8_t ol = R->SYSPATH(lowram)[0x318], oh = R->SYSPATH(lowram)[0x319];
        printf("  NMINV ($0318) = $%02X%02X\n", oh, ol);
        ram(0x0500, {0x00});
        ram(0x0600, {0xEE, 0x00, 0x05, 0x6C, 0x10, 0x06});   // INC $0500 : JMP ($0610) = the KERNAL's NMI routine
        ram(0x0610, {ol, oh});
        halt(0);
        for (int i = 0; i < 2; i++) {                       // two presses; the KERNAL's NMI (a warm start)
            halt(1); ram(0x0318, {0x00, 0x06}); halt(0);    // resets the vectors, so the hook is set each time
            run_service(20e6);
            input_frame(0x02); run_service(50e6); input_frame(0x00); run_service(300e6);
        }
        type_text("PRINT PEEK(1280)\r"); run_service(300e6);
        auto sn = screen(); dump(sn);
        check(count(sn, " 2"), "two presses of the NMI button: the NMI vector ran twice (PEEK(1280) = 2)");
    }

    if (has_lfb && !getenv("X16B_NOFB_STEP")) {       // X16B_NOFB_STEP on a LINUX_FB=1 build: the control
        printf("step 8: the Linux picture (VIDEO b0) over VERA's 640x480\n");
        auto d = status();
        printf("  linux_fb diag: frames %u, lines %u, flags %x\n", d[136], (d[137] << 4) | (d[138] >> 4), d[138] & 15);
        check(((d[137] << 4) | (d[138] >> 4)) == 576 && (d[138] & 1), "BT.656 test picture: 576 lines per frame, locked");
        spi({0x70, 0x01}); run_ns(25e6);
        cap_on = true; cap_done = false; cap_y = -1;
        while (!cap_done) run_ns(1e6);
        int white = 0; bool corner_tl = true, corner_br = true, rest_black = true;
        for (int y = 0; y < 480; y++) for (int x = 0; x < 640; x++) {
            uint32_t p = cap[y * 640 + x];
            bool w = p == 0xFFFFFF, expect = (x < 40 && y < 48) || (x >= 600 && y >= 432);
            white += w;
            if (expect && !w) { if (x < 40) corner_tl = false; else corner_br = false; }
            if (!expect && p != 0) rest_black = false;
        }
        printf("  white pixels %d (expected 3840), (5,5) %06x (620,470) %06x (320,240) %06x\n", white, cap[5 * 640 + 5], cap[470 * 640 + 620], cap[240 * 640 + 320]);
        check(corner_tl && corner_br && rest_black && white == 3840, "Linux picture: the buffer's centre 640x480, cut borders not shown");
        check(status()[60] & 0x40, "STATUS 60 b6: Linux picture shown");
        spi({0x70, 0x00}); run_ns(1e6);
        cap_on = true; cap_done = false; cap_y = -1;
        while (!cap_done) run_ns(1e6);
        uint32_t bg = cap[240 * 640 + 320];
        printf("  VIDEO 0: (320,240) %06x\n", bg);
        check(bg != 0 && bg != 0xFFFFFF, "VIDEO b0 = 0: the X16's picture again");

    } else {
    printf("step 8: no Linux picture in this bitstream: VIDEO b0 accepted and ignored\n");
    auto grab = [&]() { cap_on = true; cap_done = false; cap_y = -1; while (!cap_done) run_ns(1e6); return cap; };
    auto v0 = grab();
    spi({0x70, 0x01}); run_ns(25e6);
    auto v1 = grab(); auto d = status();
    bool diag0 = true; for (int i = 136; i < 140; i++) diag0 &= d[i] == 0;
    printf("  STATUS 59 = %02x, 60 = %02x, 136..139 = %02x %02x %02x %02x; (320,240) %06x / %06x\n", d[59], d[60],
           d[136], d[137], d[138], d[139], v0[240 * 640 + 320], v1[240 * 640 + 320]);
    check(d[59] == 0x01, "VIDEO 0x70 accepted (STATUS 59 echoes 01)");
    check(!(d[60] & 0x40) && diag0, "STATUS 60 b6 = 0 and the picture diagnostics 136..139 = 0");
    int ndiff = 0; for (int i = 0; i < 640 * 480; i++) ndiff += v1[i] != v0[i];
    printf("  pixels different from the frame before VIDEO 1: %d (the cursor blinks: up to 64)\n", ndiff);
    check(ndiff <= 64 && v1[240 * 640 + 320] == v0[240 * 640 + 320] && v0[240 * 640 + 320] != 0,
          "VIDEO b0 = 1: the HDMI output keeps the X16's picture");
    spi({0x70, 0x00}); run_ns(1e6);
    }

    printf("X16B SIM %s (%d failures)\n", fails ? "FAIL" : "PASS", fails);
    m->final(); delete m;
    return fails ? 1 : 0;
}

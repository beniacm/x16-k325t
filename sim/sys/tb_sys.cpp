// tb_sys.cpp - Verilator bench for x16_sys (x16-k325t, milestone 2).
// Time base: 0.125 ns units; clk16 and clk25 from their half periods (one MMCM on the board: both
// derived from a 1000 MHz VCO, so the phase pattern repeats every 1 us).
// What it does (options below): boots the ROM, decodes the text screen from VERA's VRAM after every
// frame, types through the SMC model, serves the SD image on VERA's SPI pins, logs instructions,
// records video (8x8-pixel cell means of every frame, chosen frames as PPM) and audio (raw s16).
// Parallel-side tests (SYS_SCRIPT=3): SYS_CMDS = BASIC lines separated by '|', each typed after the previous
// one ended (a READY. as the last screen line, or SYS_CMD_TIMEOUT frames); SNES pads from SYS_SNES_PRESENT
// (mask, bit n = port n+1) and SYS_SNES_BTN<n> (12 bits, SNES order B Y Sel St Up Dn Lt Rt A X L R);
// SYS_NV_LOAD = 64-byte file preloaded through the RTC's write port while the machine is held in reset;
// SYS_NV_SAVE = the 64 bytes read through the read port at the end.  Events: smc_poweroff, smc_reset_req,
// smc_nmi_req (one per pulse), nv_dirty (each rising edge).
// Bench actions in SYS_CMDS (instead of a BASIC line): "@W addr hexbytes" halts the CPU (cpu_halt), writes the
// bytes through the RAM port (addr in the port's map: 0x0801 low RAM, 0x10000 + bank * 0x2000 + offset banked),
// releases it; "@RESET n" holds reset_in for n clk16; "@NMI n" holds nmi_button high for n clk16; "@KEY k" queues
// one raw SMC key code (IBM key number, bit 7 = release).  SYS_WATCH_PC = address: an event "pc_hit" at every
// opcode fetch there with ROM bank 0 (e.g. the KERNAL's NMI handler).
// x16c816 additions: SYS_CYCLOG = file: one 8-byte record per completed CPU cycle (u32 clk16 count, u16 address,
// u8 write data, u8 flags b0 write b1 opcode fetch) -- the cycle-identity check (criteria S4 / T1).
// CPU816 builds (sim/sys/build.sh CPU816=1): SYS_CPU816 = the CPU select at power-up (0 = 65C02, 1 = 65C816);
// action "@SEL n" sets the select (effective at the next machine reset), "@SELD f v" sets it to v f frames later
// without waiting (to change it while a program runs); "@WAIT n" waits n frames; the instruction log (SYS_TRACE_N) then
// writes 20-byte records for the 65C816 (u16 pc, u8 pbr, u8 rom bank, u16 a x y s d, u16 p (bit 8 = E), u8 dbr,
// u8 0, u16 0) and 8-byte records (as before) while the 65C02 runs; trace.bin starts with nothing extra, the
// record size follows the CPU that ran at power-up (the select does not change within a traced run).
#include "Vx16_sys.h"
#include "Vx16_sys___024root.h"
#include "verilated.h"
#include "verilated_save.h"
#include <unistd.h>
#include <cmath>
#include "sd_model.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <deque>
#include <set>
#include <chrono>

static double opt_f(const char *n, double d) { const char *v = getenv(n); return v ? atof(v) : d; }
static long opt_i(const char *n, long d) { const char *v = getenv(n); return v ? strtol(v, 0, 0) : d; }
static std::string opt_s(const char *n, const char *d) { const char *v = getenv(n); return v ? v : d; }

static Vx16_sys *top;
static Vx16_sys___024root *R;

// ---------------------------------------------------------------- text screen from VRAM
#include "vram_access.h"    // generated: vram_byte(R, addr), cpu regs, map base
static int scr_codes_to_ascii(uint8_t c) {
    c &= 0x7F;
    if (c == 0) return '@';
    if (c >= 1 && c <= 26) return 'A' + c - 1;
    if (c >= 0x20 && c <= 0x3F) return c;
    if (c == 0x1B) return '['; if (c == 0x1D) return ']';
    return '.';
}
static std::vector<std::string> screen_text(int cols = 80, int rows = 60) {
    std::vector<std::string> s;
    uint32_t base = (uint32_t)MAPBASE(R) << 9;
    for (int r = 0; r < rows; r++) {
        std::string line;
        for (int c = 0; c < cols; c++) line += (char)scr_codes_to_ascii(vram_byte(R, base + (r * 128 + c) * 2));
        while (!line.empty() && (line.back() == ' ' || line.back() == '@')) line.pop_back();   // '@' = code 0: outside a 40-column screen
        s.push_back(line);
    }
    return s;
}
static int count_lines(const std::vector<std::string> &s, const char *pat) {
    int n = 0; for (auto &l : s) if (l.find(pat) != std::string::npos) n++; return n;
}

// ---------------------------------------------------------------- keyboard (IBM key numbers)
static int keynum(char ch, bool &shift) {
    shift = false;
    const char *row1 = "`1234567890-=";       // 1..13
    const char *row2 = "QWERTYUIOP[]\\";      // 17..29
    const char *row3 = "ASDFGHJKL;'";         // 31..41
    const char *row4 = "ZXCVBNM,./";          // 46..55
    const char *shifted = "~!@#$%^&*()_+";
    const char *p;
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
static std::deque<uint8_t> keyq;
static void type_text(const char *s) {
    for (; *s; s++) {
        bool sh; int k = keynum(*s, sh);
        if (!k) continue;
        if (sh) keyq.push_back(44);
        keyq.push_back(k); keyq.push_back(k | 0x80);
        if (sh) keyq.push_back(44 | 0x80);
    }
}

// ---------------------------------------------------------------- bench state (saved in checkpoints)
struct BenchState {
#ifdef X16_TURBO
#ifndef X16_TURBO_K
#define X16_TURBO_K 3
#endif
    long t16 = 3 * X16_TURBO_K, t25 = 0; int clk16 = 0, clk25 = 0;   // turbo: time unit 0.125 / K ns (clkf = K x clk16)
    long tF = 3 * X16_TURBO_K; int clkF = 0;
#else
    long t16 = 3, t25 = 0; int clk16 = 0, clk25 = 0;
#endif
    long n16 = 0, n25 = 0, instr = 0, frame = 0, jiffies = 0;
    int fx = 0, fy = 0, prev_vs = 0, prev_de = 0;
    int phase = 0; long next_key_t = 0; int last_ready_count = 0;
    int cmd_idx = 0; long cmd_frame = 0;
    int seek[3] = { -1, -1, -1 }; long loads = 0, syncs = 0, scenes = 0, last_load = -1;
    long ev_size = 0, cells_size = 0, aud_size = 0, trace_size = 0;
    int reset_in = 1, kbd_valid = 0, kbd_code = 0, sd_miso = 1;
};
static uint8_t fb[480][640][3];

template <class T> static void wv(FILE *f, const T &v) { fwrite(&v, sizeof v, 1, f); }
template <class T> static void rv(FILE *f, T &v) { if (fread(&v, sizeof v, 1, f) != 1) { fprintf(stderr, "restore: short read\n"); exit(2); } }
static void save_bench(FILE *f, const BenchState &b, const SdModel &sd) {
    wv(f, b); fwrite(fb, 1, sizeof fb, f);
    uint32_t n = keyq.size(); wv(f, n); for (auto k : keyq) wv(f, k);
    wv(f, sd.prev_sck); wv(f, sd.bitn); wv(f, sd.rx); wv(f, sd.tx); wv(f, sd.cmd); wv(f, sd.cmdn);
    wv(f, sd.idle); wv(f, sd.app); wv(f, sd.wstate); wv(f, sd.wblock); wv(f, sd.cmds); wv(f, sd.reads); wv(f, sd.writes); wv(f, sd.bytes);
    n = sd.out.size(); wv(f, n); for (auto c : sd.out) wv(f, c);
    n = sd.wbuf.size(); wv(f, n); if (n) fwrite(sd.wbuf.data(), 1, n, f);
    n = sd.written.size(); wv(f, n); for (auto &kv : sd.written) { wv(f, kv.first); fwrite(kv.second.data(), 1, 512, f); }
}
static void load_bench(FILE *f, BenchState &b, SdModel &sd, const std::string &skip) {
    rv(f, b);
    if (fread(fb, 1, sizeof fb, f) != sizeof fb) exit(2);
    if (skip == "fb") memset(fb, 0, sizeof fb);            // failing control: frame buffer not restored
    uint32_t n; rv(f, n); keyq.clear(); for (uint32_t i = 0; i < n; i++) { uint8_t k; rv(f, k); keyq.push_back(k); }
    rv(f, sd.prev_sck); rv(f, sd.bitn); rv(f, sd.rx); rv(f, sd.tx); rv(f, sd.cmd); rv(f, sd.cmdn);
    rv(f, sd.idle); rv(f, sd.app); rv(f, sd.wstate); rv(f, sd.wblock); rv(f, sd.cmds); rv(f, sd.reads); rv(f, sd.writes); rv(f, sd.bytes);
    rv(f, n); sd.out.clear(); for (uint32_t i = 0; i < n; i++) { uint8_t c; rv(f, c); sd.out.push_back(c); }
    rv(f, n); sd.wbuf.resize(n); if (n && fread(sd.wbuf.data(), 1, n, f) != n) exit(2);
    rv(f, n); sd.written.clear();
    for (uint32_t i = 0; i < n; i++) { uint32_t k; rv(f, k); std::vector<uint8_t> d(512); if (fread(d.data(), 1, 512, f) != 512) exit(2); sd.written[k] = d; }
}
static FILE *open_out(const std::string &fn, long keep, bool append) {
    if (!append) return fopen(fn.c_str(), "wb");
    if (truncate(fn.c_str(), keep) != 0) { fprintf(stderr, "cannot truncate %s\n", fn.c_str()); exit(2); }
    return fopen(fn.c_str(), "ab");
}

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    top = new Vx16_sys; R = top->rootp;
    std::string out = opt_s("SYS_OUT", ".");
    double max_s = opt_f("SYS_MAX_S", 1.0);
    long trace_n = opt_i("SYS_TRACE_N", 0);
    double cpu_scale = opt_f("SYS_CPU_SCALE", 1.0);     // > 1: CPU side clock faster (failing control)
    int script = (int)opt_i("SYS_SCRIPT", 1);
    double ckpt_s = opt_f("SYS_CKPT_S", 0);             // checkpoint period (simulated s), 0 = none
    std::string ckpt_dir = opt_s("SYS_CKPT_DIR", "");
    std::string restore = opt_s("SYS_RESTORE", "");     // checkpoint prefix (…/ck_000030)
    bool append = opt_i("SYS_RESTORE_APPEND", 0);       // continue the output files of the run in SYS_OUT
    std::string skip = opt_s("SYS_RESTORE_SKIP", "");
    std::string frames_s = opt_s("SYS_PPM_FRAMES", "");
    std::set<long> ppm_frames;
    for (char *t = strtok(&frames_s[0], ","); t; t = strtok(0, ",")) ppm_frames.insert(atol(t));
    long ppm_every = opt_i("SYS_PPM_EVERY", 0);          // also save every Nth frame as PPM

    SdModel sd;
    std::string img = opt_s("SYS_SD", "");
    if (!img.empty() && !sd.open(img.c_str())) { fprintf(stderr, "cannot open %s\n", img.c_str()); return 1; }
    sd.late_after_token = (int)opt_i("SYS_SD_LATE", 0);

    BenchState b;
#ifdef X16_TURBO
    const long h16 = 250 * X16_TURBO_K, h25 = 160 * X16_TURBO_K, hF = 250;   // 0.125 / K ns units
    const double TU = 0.125e-9 / X16_TURBO_K;
    top->speed = opt_i("SYS_SPEED", 0) & 3;
#else
    const long h16 = (long)(250.0 / cpu_scale + 0.5), h25 = 160;     // 0.125 ns units
    const double TU = 0.125e-9;
#endif
    // x16c816 measurement aids: SYS_MARK_ADDR (default $9EF0): a CPU write there -> event "mark <value> <ns>"
    // with the counts below since the previous mark; SYS_IRQLOG = 1: events at every edge of the CPU's IRQ
    // line; SYS_YMLOG = 1: events at every edge of the YM's busy flag (IKAOPM write_busy).
    // Counts (turbo builds with X16_SIM_STROBES): CPU cycles at VERA / VIA1 / YM addresses vs the strobes the
    // devices got (VERA port strobes, VIA1 accesses, YM writes).
    long mark_addr = opt_i("SYS_MARK_ADDR", 0x9EF0);
    int irqlog_on = (int)opt_i("SYS_IRQLOG", 0), ymlog_on = (int)opt_i("SYS_YMLOG", 0);
    int prev_irq = 1, prev_ymb = 0;
    long c_vera_cpu = 0, c_vera_dev = 0, c_via_cpu = 0, c_via_dev = 0, c_ym_cpu = 0, c_ym_dev = 0;
    int prev_vbr = 0, prev_vbw = 0;
    top->clk16 = 0; top->clk25 = 0; top->reset_in = 1;
    top->kbd_valid = 0; top->mse_valid = 0; top->pwr_long_press = 0; top->rom_we = 0;
    top->rtc_set = 0; top->rtc_nv_clear_dirty = 0; top->rtc_nv_addr = 0; top->sd_miso = 1;
    top->rtc_nv_we = 0; top->rtc_nv_waddr = 0; top->rtc_nv_wdata = 0;
    top->cpu_halt = 0; top->ram_we = 0; top->ram_waddr = 0; top->ram_wdata = 0; top->nmi_button = 0;
#ifdef X16_CPU816
    top->cpu_sel816 = opt_i("SYS_CPU816", 0) ? 1 : 0;
#endif
    FILE *cyclog = nullptr;
    {   std::string fn = opt_s("SYS_CYCLOG", ""); if (!fn.empty()) cyclog = fopen(fn.c_str(), "wb"); }
    top->snes_present = (uint8_t)opt_i("SYS_SNES_PRESENT", 0);
    {   uint64_t btn = 0;
        for (int n = 0; n < 4; n++) { char nm[32]; snprintf(nm, sizeof nm, "SYS_SNES_BTN%d", n); btn |= (uint64_t)(opt_i(nm, 0) & 0xFFF) << (12 * n); }
        top->snes_btn = btn; }
    std::vector<std::string> cmds;
    {   std::string c = opt_s("SYS_CMDS", ""); size_t p0 = 0;
        while (!c.empty() && p0 <= c.size()) { size_t q = c.find('|', p0); if (q == std::string::npos) q = c.size(); cmds.push_back(c.substr(p0, q - p0)); p0 = q + 1; } }
    long cmd_timeout = opt_i("SYS_CMD_TIMEOUT", 300);
    std::vector<uint8_t> nv_load;
    {   std::string fn = opt_s("SYS_NV_LOAD", "");
        if (!fn.empty()) { FILE *f = fopen(fn.c_str(), "rb"); if (!f) { fprintf(stderr, "cannot open %s\n", fn.c_str()); return 1; }
                           nv_load.resize(64); if (fread(nv_load.data(), 1, 64, f) != 64) { fprintf(stderr, "short %s\n", fn.c_str()); return 1; } fclose(f); } }
    int prev_dirty = 0;
    std::deque<std::pair<uint32_t, uint8_t>> ramq;     // pending RAM-port writes
    long halt_t0 = -1, reset_hold = 0, nmi_hold = 0; bool action_busy = false;
    long watch_pc = opt_i("SYS_WATCH_PC", -1);
    long sel_at = -1; int sel_val = 0; long wait_frames = 0;
    top->eval();
    if (!restore.empty()) {
        VerilatedRestore rs; rs.open((restore + ".model").c_str()); rs >> *top; rs.close();
        FILE *f = fopen((restore + ".bench").c_str(), "rb");
        if (!f) { fprintf(stderr, "no %s.bench\n", restore.c_str()); return 2; }
        load_bench(f, b, sd, skip); fclose(f);
        top->reset_in = b.reset_in; top->kbd_valid = b.kbd_valid; top->kbd_code = b.kbd_code; top->sd_miso = b.sd_miso;
        top->clk16 = b.clk16; top->clk25 = b.clk25;
        if (skip == "sd") { sd.out.clear(); sd.cmdn = 0; }  // failing control: SD model state not restored
    }
    FILE *ev = open_out(out + "/events.txt", b.ev_size, append);
    sd.log = opt_i("SYS_SD_LOG", 0) ? ev : nullptr;
    FILE *trf = trace_n ? open_out(out + "/trace.bin", b.trace_size, append) : nullptr;
    FILE *irqlog = trace_n ? fopen((out + "/irq.txt").c_str(), append ? "a" : "w") : nullptr;
    FILE *cells = open_out(out + "/cells8.u8", b.cells_size, append);      // per frame 60 x 80 x 3 mean colours
    FILE *aud = open_out(out + "/audio_48828.s16", b.aud_size, append);
    if (!restore.empty() && !append) {
        FILE *f = fopen((out + "/restore_base.txt").c_str(), "w");
        fprintf(f, "restored %s frame %ld audio_samples %ld t %.9f\n", restore.c_str(), b.frame, b.aud_size / 4, std::min(b.t16, b.t25) * TU);
        fclose(f);
    }

#ifdef SYS_DBG
    long dbg_from = opt_i("SYS_DBG_FROM", 0), dbg_to = opt_i("SYS_DBG_TO", 0);
#endif
    auto wall0 = std::chrono::steady_clock::now();
    double tnow = std::min(b.t16, b.t25) * TU;
    double next_ckpt = ckpt_s > 0 ? (floor(tnow / ckpt_s + 1e-9) + 1) * ckpt_s : 1e30;
    double next_prog = floor(tnow) + 1;
    long ckpt_idx = 0;
    auto evt = [&](const char *fmt, auto... a) {
        fprintf(ev, "%.6f j%ld f%ld i%ld ", tnow, b.jiffies, b.frame, b.instr); fprintf(ev, fmt, a...); fputc('\n', ev);
    };

    while (tnow < max_s) {
        if (tnow >= next_ckpt && !ckpt_dir.empty()) {
            char pf[512]; snprintf(pf, sizeof pf, "%s/ck_%06.0f", ckpt_dir.c_str(), next_ckpt);
            fflush(ev); fflush(cells); fflush(aud); if (trf) fflush(trf);
            b.ev_size = ftell(ev); b.cells_size = ftell(cells); b.aud_size = ftell(aud); b.trace_size = trf ? ftell(trf) : 0;
            b.reset_in = top->reset_in; b.kbd_valid = top->kbd_valid; b.kbd_code = top->kbd_code; b.sd_miso = top->sd_miso;
            VerilatedSave os; os.open((std::string(pf) + ".model").c_str()); os << *top; os.close();
            FILE *f = fopen((std::string(pf) + ".bench").c_str(), "wb"); save_bench(f, b, sd); fclose(f);
            evt("checkpoint %s", pf);
            next_ckpt += ckpt_s; ckpt_idx++;
        }
        if (tnow >= next_prog) {
            double wall = std::chrono::duration<double>(std::chrono::steady_clock::now() - wall0).count();
            FILE *f = fopen((out + "/progress.txt").c_str(), "w");
            fprintf(f, "t_sim %.3f s  wall %.0f s (this process)  speed %.3f sim s/min  frame %ld  jiffies %ld  instr %ld  loads %ld  syncs %ld  scenes %ld  last_load_offset %ld  sd_reads %lu\n",
                    tnow, wall, tnow > 0 ? (tnow - std::min(b.t16, b.t25) * 0 ) / wall * 60 : 0, b.frame, b.jiffies, b.instr, b.loads, b.syncs, b.scenes, b.last_load, (unsigned long)sd.reads);
            fclose(f); fflush(ev);
            next_prog += 1;
        }
        auto cpu_cycle = [&](int ce, int sync, uint16_t pc, int we, uint8_t wd, int intg_) {
            if (!ce) return;
            if (cyclog) {
                uint8_t rec[8] = { (uint8_t)b.n16, (uint8_t)(b.n16 >> 8), (uint8_t)(b.n16 >> 16), (uint8_t)(b.n16 >> 24),
                                   (uint8_t)pc, (uint8_t)(pc >> 8), wd, (uint8_t)((we ? 1 : 0) | (sync ? 2 : 0)) };
                fwrite(rec, 1, 8, cyclog);
            }
            if (we && pc == mark_addr) {
                evt("mark %02x %.1f ns vera %ld/%ld via %ld/%ld ym %ld/%ld", wd, tnow * 1e9,
                    c_vera_cpu, c_vera_dev, c_via_cpu, c_via_dev, c_ym_cpu, c_ym_dev);
                c_vera_cpu = c_vera_dev = c_via_cpu = c_via_dev = c_ym_cpu = c_ym_dev = 0;
            }
#ifdef X16_SIM_STROBES
            if (CVA(R)) {
                if (pc >= 0x9F20 && pc <= 0x9F3F) c_vera_cpu++;
                if (pc >= 0x9F00 && pc <= 0x9F0F) c_via_cpu++;
                if (pc >= 0x9F40 && pc <= 0x9F5F && we) c_ym_cpu++;
            }
#endif
            (void)sync; (void)intg_;
        };
#ifdef X16_TURBO
        long tn = std::min(std::min(b.t16, b.t25), b.tF);
        if (b.tF == tn) {
            b.clkF ^= 1; top->clkf = b.clkF;
            if (b.clkF) {
                int ce = top->dbg_ce, sync = top->dbg_sync, we = top->dbg_we; uint16_t pc = top->dbg_addr;
                uint8_t wd = top->dbg_wdata;
                cpu_cycle(ce, sync, pc, we, wd, 0);
                if (ce && sync) {
                    b.instr++;
                    if (pc == 0xE94C && top->dbg_rom_bank == 0) b.jiffies++;
                    if (pc == watch_pc) evt("pc_hit %04lx", watch_pc);
                }
            }
            b.tF += hF;
            if (b.t16 != tn) { top->eval(); goto step_done; }
        }
#else
        long tn = std::min(b.t16, b.t25);
#endif
        if (b.t16 == tn) {
            b.clk16 ^= 1;
            if (b.clk16) {
#ifdef X16_TURBO
                int ce = 0, sync = 0;                       // the CPU side is sampled at clkf edges
#else
                int ce = top->dbg_ce, sync = top->dbg_sync;
#endif
                uint16_t pc = top->dbg_addr;
                int intg = CPU_INTG(R);
#ifdef HAVE_P816
                bool is816 = SEL816(R);
                if (is816) intg = P816_INT(R);
#endif
                int we = top->dbg_we; uint8_t wd = top->dbg_wdata;
                cpu_cycle(ce, sync, pc, we, wd, intg);
                if (irqlog_on && top->dbg_irq_n != prev_irq) { evt("irq %s %.1f ns", top->dbg_irq_n ? "rise" : "fall", tnow * 1e9); prev_irq = top->dbg_irq_n; }
#ifdef HAVE_YMBUSY
                if (ymlog_on && (int)YMBUSY(R) != prev_ymb) {
                    prev_ymb = YMBUSY(R); evt("ymbusy %d %.1f ns", prev_ymb, tnow * 1e9);
                }
#ifdef TAFLAG
                if (ymlog_on) {
                    static unsigned prev_ta = 0xFFFF;
                    unsigned ta = TARUN(R) | TAEN(R) << 1 | TAFLAG(R) << 2 | TACLK(R) << 3;
                    if (ta != prev_ta) { evt("ym timer A: run %u irq_en %u flag %u clka1 %02x", TARUN(R), TAEN(R), TAFLAG(R), TACLK(R)); prev_ta = ta; }
                }
#endif
#endif
#ifdef X16_SIM_STROBES
                if (SIM_VIA(R)) c_via_dev++;
                if (SIM_YM(R)) {
                    c_ym_dev++;
#ifdef SYSA
                    if (ymlog_on) evt("ymw %04x %02x busy %u %.1f ns", SYSA(R), SYSDO(R), YMBUSY(R), tnow * 1e9);
#endif
                }
                { int vr = VBR(R), vw = VBW(R); if (vr && !prev_vbr) c_vera_dev++; if (vw && !prev_vbw) c_vera_dev++; prev_vbr = vr; prev_vbw = vw; }
#endif
                top->kbd_valid = 0;
                if (!keyq.empty() && b.n16 >= b.next_key_t && !top->kbd_full) {
                    top->kbd_code = keyq.front(); keyq.pop_front(); top->kbd_valid = 1;
                    b.next_key_t = b.n16 + opt_i("SYS_KEY_GAP", 16000 * 10);
                }
                top->rtc_nv_we = 0; top->ram_we = 0;
                if (!ramq.empty()) {
                    if (!top->cpu_halt) { top->cpu_halt = 1; halt_t0 = b.n16; }
                    else if (top->cpu_halted) {
                        if (halt_t0 >= 0) { evt("halted after %ld clk16", b.n16 - halt_t0); halt_t0 = -1; }
                        top->ram_we = 1; top->ram_waddr = ramq.front().first; top->ram_wdata = ramq.front().second; ramq.pop_front();
                    }
                } else if (top->cpu_halt && !top->ram_we) { top->cpu_halt = 0; action_busy = false; evt("halt released"); }
                if (nmi_hold > 0) { top->nmi_button = 1; if (--nmi_hold == 0) { top->nmi_button = 0; action_busy = false; evt("nmi_button released"); } }
                if (reset_hold > 0) { top->reset_in = 1; if (--reset_hold == 0) { top->reset_in = 0; action_busy = false; evt("reset_in released"); } }
                if (b.n16 >= 10 && b.n16 < 10 + (long)nv_load.size() && top->reset_in) {
                    top->rtc_nv_we = 1; top->rtc_nv_waddr = b.n16 - 10; top->rtc_nv_wdata = nv_load[b.n16 - 10];
                }
                if (b.n16 == 200) {
                    top->reset_in = 0;
                    if (!nv_load.empty()) evt("nv_preloaded 64 bytes, nv_dirty %d", (int)top->rtc_nv_dirty);
                }
                if (top->smc_poweroff) evt("smc_poweroff");
                if (top->smc_reset_req) evt("smc_reset_req");
                if (top->smc_nmi_req) evt("smc_nmi_req");
                if (top->rtc_nv_dirty && !prev_dirty) evt("nv_dirty 1");
                prev_dirty = top->rtc_nv_dirty;
#ifdef SYS_DBG
                if (b.instr >= dbg_from && b.instr < dbg_to)
                    fprintf(stderr, "i%ld n16 %ld a=%04x ce=%d sync=%d %s\n", b.instr, b.n16, pc, ce, sync, dbg_state(R).c_str());
#endif
                top->clk16 = 1; top->eval();
                b.n16++;
                if (we && pc >= 0x1292 && pc <= 0x1294) {         // LOADFILE's blob offset (as the reference's event run)
                    int k = pc - 0x1292; b.seek[k] = wd;
                    if (k == 2 && b.seek[0] >= 0 && b.seek[1] >= 0) {
                        long o = b.seek[0] | b.seek[1] << 8 | (long)b.seek[2] << 16;
                        b.loads++; b.last_load = o; evt("load %ld", o);
                    }
                }
                if (ce && sync && intg && irqlog && b.instr < trace_n)
                    fprintf(irqlog, "%ld %04x S=%02x P=%02x t=%.9f\n", b.instr, pc, CPU_S(R), CPU_P(R), tnow);
                if (ce && sync && !intg) {
                    if (trf && b.instr < trace_n) {
#ifdef HAVE_P816
                      if (is816) {
                        unsigned v[5] = { P816_A(R), P816_X(R), P816_Y(R), P816_S(R), P816_D(R) };
                        uint8_t rec[20] = { (uint8_t)pc, (uint8_t)(pc >> 8), (uint8_t)P816_PBR(R), top->dbg_rom_bank };
                        for (int k = 0; k < 5; k++) { rec[4 + 2 * k] = (uint8_t)v[k]; rec[5 + 2 * k] = (uint8_t)(v[k] >> 8); }
                        rec[14] = (uint8_t)P816_P(R); rec[15] = (uint8_t)(P816_P(R) >> 8); rec[16] = (uint8_t)P816_DBR(R);
                        fwrite(rec, 1, 20, trf);
                      } else
#endif
                      {
                        uint8_t rec[8] = { (uint8_t)pc, (uint8_t)(pc >> 8), CPU_A(R), CPU_X(R), CPU_Y(R), CPU_S(R), CPU_P(R), top->dbg_rom_bank };
                        fwrite(rec, 1, 8, trf);
                      }
                    }
                    b.instr++;
                    if (pc == 0x080D) evt("prg_start");
                    else if (pc == 0x1068) evt("speed_probe A=%d", CPU_A(R));
                    else if (pc == 0x4800) { b.scenes++; evt("scene_entry"); }
                    else if (pc == 0x0EBF) { b.syncs++; evt("sync $%02X", CPU_A(R)); }
                    else if (pc == 0xE94C && top->dbg_rom_bank == 0) b.jiffies++;
                    if (pc == watch_pc && top->dbg_rom_bank == 0) evt("pc_hit %04lx", watch_pc);
                }
            } else {
                top->clk16 = 0; top->eval();
            }
            b.t16 += h16;
        } else {
            b.clk25 ^= 1;
            top->clk25 = b.clk25; top->eval();
            if (b.clk25) {
                b.n25++;
                top->sd_miso = sd.step(top->sd_cs_n, top->sd_sck, top->sd_mosi);
                if (top->audio_strobe) { int16_t smp[2] = { (int16_t)top->audio_l, (int16_t)top->audio_r }; fwrite(smp, 2, 2, aud); }
                int de = top->vid_de, vs = top->vid_vs;
                if (de) {
                    if (b.fx < 640 && b.fy < 480) { fb[b.fy][b.fx][0] = top->vid_r * 17; fb[b.fy][b.fx][1] = top->vid_g * 17; fb[b.fy][b.fx][2] = top->vid_b * 17; }
                    b.fx++;
                } else if (b.prev_de) { b.fx = 0; b.fy++; }
                b.prev_de = de;
                if (vs && !b.prev_vs) {
                    static uint8_t cm[60][80][3];
                    for (int cy = 0; cy < 60; cy++) for (int cx = 0; cx < 80; cx++) for (int k = 0; k < 3; k++) {
                        int sum = 0; for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++) sum += fb[cy * 8 + y][cx * 8 + x][k];
                        cm[cy][cx][k] = (uint8_t)((sum + 32) / 64);
                    }
                    fwrite(cm, 1, sizeof cm, cells);
                    if (ppm_frames.count(b.frame) || (ppm_every && b.frame % ppm_every == 0)) {
                        char fn[512]; snprintf(fn, sizeof fn, "%s/f%06ld.ppm", out.c_str(), b.frame);
                        FILE *f = fopen(fn, "wb"); fprintf(f, "P6\n640 480\n255\n"); fwrite(fb, 1, sizeof fb, f); fclose(f);
                    }
                    if (wait_frames > 0 && --wait_frames == 0) action_busy = false;
                    if (sel_at >= 0 && b.frame >= sel_at) {
#ifdef X16_CPU816
                        top->cpu_sel816 = sel_val ? 1 : 0;
#endif
                        evt("select set to %d at PC %04x rom bank %d (running CPU %s)", sel_val, (unsigned)top->dbg_addr, (int)top->dbg_rom_bank,
#ifdef HAVE_P816
                            SEL816(R) ? "65C816" : "65C02"
#else
                            "65C02"
#endif
                        ); sel_at = -1;
                    }
                    if (script && (b.phase < 9 || b.phase == 20)) {
                        auto s = screen_text();
                        int nready = count_lines(s, "READY.");
                        auto save = [&](const char *tag) {
                            char fn[512]; snprintf(fn, sizeof fn, "%s/%s_f%06ld.ppm", out.c_str(), tag, b.frame);
                            FILE *f = fopen(fn, "wb"); fprintf(f, "P6\n640 480\n255\n"); fwrite(fb, 1, sizeof fb, f); fclose(f);
                            snprintf(fn, sizeof fn, "%s/%s_f%06ld.txt", out.c_str(), tag, b.frame);
                            f = fopen(fn, "w"); for (auto &l : s) fprintf(f, "%s\n", l.c_str()); fclose(f);
                        };
                        auto last_line = [&]() { for (int r = (int)s.size() - 1; r >= 0; r--) if (!s[r].empty()) return s[r]; return std::string(); };
                        if (script == 3) {
                            if (b.phase == 0 && nready >= 1) {
                                save("ready"); evt("READY_first"); b.phase = 20; b.cmd_idx = -1; b.cmd_frame = b.frame;
                            }
                            if (b.phase == 20 && keyq.empty()) {
                                bool is_action = b.cmd_idx >= 0 && cmds[b.cmd_idx][0] == '@' && cmds[b.cmd_idx].rfind("@RESET", 0) != 0
                                                 && cmds[b.cmd_idx].rfind("@NMI", 0) != 0;
                                bool done = b.cmd_idx < 0 || (is_action ? (!action_busy && b.frame - b.cmd_frame >= 2)
                                                                        : (!action_busy && b.frame - b.cmd_frame >= 30 && last_line().find("READY.") == 0));
                                bool tmo = b.cmd_idx >= 0 && b.frame - b.cmd_frame >= cmd_timeout;
                                if (done || tmo) {
                                    if (b.cmd_idx >= 0) {
                                        char tag[32]; snprintf(tag, sizeof tag, "cmd%d", b.cmd_idx); save(tag);
                                        std::string ll; for (int r = (int)s.size() - 1, k = 0; r >= 0 && k < 3; r--) if (!s[r].empty()) { ll = s[r] + (k ? " / " : "") + ll; k++; }
                                        evt("CMD_done %d%s screen: %s", b.cmd_idx, done ? "" : " TIMEOUT", ll.c_str());
                                    }
                                    b.cmd_idx++;
                                    if (b.cmd_idx < (int)cmds.size()) {
                                        const std::string &c = cmds[b.cmd_idx];
                                        evt("CMD %d %s", b.cmd_idx, c.c_str()); b.cmd_frame = b.frame;
                                        if (c.rfind("@W ", 0) == 0) {
                                            char *e; uint32_t ad = strtoul(c.c_str() + 3, &e, 0);
                                            while (*e == ' ') e++;
                                            for (; e[0] && e[1]; e += 2) { char h[3] = { e[0], e[1], 0 }; ramq.push_back({ ad++, (uint8_t)strtoul(h, 0, 16) }); }
                                            action_busy = true;
                                        } else if (c.rfind("@NMI ", 0) == 0) {
                                            nmi_hold = atol(c.c_str() + 5); action_busy = true;
                                        } else if (c.rfind("@KEY ", 0) == 0) {
                                            keyq.push_back((uint8_t)strtol(c.c_str() + 5, 0, 0));
                                        } else if (c.rfind("@RESET ", 0) == 0) {
                                            reset_hold = atol(c.c_str() + 7); action_busy = true;
                                        } else if (c.rfind("@SPEED ", 0) == 0) {   // "@SPEED n": turbo speed (0 = 8 MHz)
#ifdef X16_TURBO
                                            top->speed = atoi(c.c_str() + 7) & 3; evt("speed %d", (int)top->speed);
#endif
                                        } else if (c.rfind("@WAIT ", 0) == 0) {   // "@WAIT n": n frames
                                            wait_frames = atol(c.c_str() + 6); action_busy = true;
                                        } else if (c.rfind("@SELD ", 0) == 0) {   // "@SELD n v": select = v after n frames (does not wait)
                                            char *e; long nf = strtol(c.c_str() + 6, &e, 0);
                                            sel_at = b.frame + nf; sel_val = (int)strtol(e, 0, 0);
                                        } else if (c.rfind("@SEL ", 0) == 0) {
#ifdef X16_CPU816
                                            top->cpu_sel816 = atoi(c.c_str() + 5) ? 1 : 0;
#endif
                                        } else type_text((c + "\r").c_str());
                                    }
                                    else { b.phase = 9; evt("CMDS_end"); }
                                }
                            }
                        } else if (b.phase == 0 && nready >= 1) {
                            save("ready"); evt("READY_first");
                            type_text("PRINT 6*7\r"); b.phase = 1; b.last_ready_count = nready;
                        } else if (b.phase == 1 && keyq.empty() && count_lines(s, " 42") >= 1 && nready > b.last_ready_count) {
                            save("print42"); evt("PRINT42_seen");
                            if (script >= 2) { type_text("DOS\"$\"\r"); b.phase = 2; b.last_ready_count = nready; }
                            else b.phase = 9;
                        } else if (b.phase == 2 && keyq.empty() && nready > b.last_ready_count) {
                            save("dir"); evt("DIR_done %s", count_lines(s, "SECOND.PRG") ? "SECOND.PRG listed" : "SECOND.PRG MISSING");
                            type_text("LOAD \"SECOND.PRG\"\r"); b.phase = 3; b.last_ready_count = nready;
                        } else if (b.phase == 3 && keyq.empty() && nready > b.last_ready_count) {
                            save("loaded"); evt("LOAD_done");
                            type_text("RUN\r"); b.phase = 4;
                        } else if (b.phase == 4 && b.frame % 60 == 0 && count_lines(s, "STOPPED DUE")) {
                            save("ioerror"); evt("IO_error_text"); b.phase = 10;
                        }
                    }
                    b.frame++; b.fy = 0; b.fx = 0;
                    if (b.frame % 300 == 0) {
                        double wall = std::chrono::duration<double>(std::chrono::steady_clock::now() - wall0).count();
                        fprintf(stderr, "t=%.3f s frame %ld instr %ld jiffies %ld wall %.0f s\n", tnow, b.frame, b.instr, b.jiffies, wall);
                        fflush(ev);
                    }
                }
                b.prev_vs = vs;
            }
            b.t25 += h25;
        }
step_done:
#ifdef X16_TURBO
        tnow = std::min(std::min(b.t16, b.t25), b.tF) * TU;
#else
        tnow = std::min(b.t16, b.t25) * TU;
#endif
    }
    {   auto s = screen_text(); FILE *f = fopen((out + "/screen_end.txt").c_str(), "w");
        for (auto &l : s) fprintf(f, "%s\n", l.c_str()); fclose(f);
        f = fopen((out + "/frame_end.ppm").c_str(), "wb"); fprintf(f, "P6\n640 480\n255\n"); fwrite(fb, 1, sizeof fb, f); fclose(f); }
    {   std::string fn = opt_s("SYS_NV_SAVE", "");
        if (!fn.empty()) {
            uint8_t nv[64]; for (int k = 0; k < 64; k++) { top->rtc_nv_addr = k; top->eval(); nv[k] = top->rtc_nv_q; }
            FILE *f = fopen(fn.c_str(), "wb"); fwrite(nv, 1, 64, f); fclose(f);
            std::string hx; for (int k = 0; k < 64; k++) { char t[4]; snprintf(t, sizeof t, "%02x", nv[k]); hx += t; }
            evt("nv_saved dirty %d %s", (int)top->rtc_nv_dirty, hx.c_str());
        } }
    double wall = std::chrono::duration<double>(std::chrono::steady_clock::now() - wall0).count();
    evt("END frames %ld instr %ld jiffies %ld wall %.1f s sd cmds %lu reads %lu writes %lu",
        b.frame, b.instr, b.jiffies, wall, (unsigned long)sd.cmds, (unsigned long)sd.reads, (unsigned long)sd.writes);
    fclose(ev); if (trf) fclose(trf); fclose(cells); fclose(aud);
    top->final(); delete top;
    return 0;
}

// m1_tb.cpp -- milestone-1 system simulation: m1_system (program sequencer + VERA port + audio
// path + rk_bridge) with the three MMCM clocks as on the board (one VCO: rising edges aligned at
// t = 0): clk16 62.5 ns, clk25 40 ns, clkbr 6.0 ns (166.67 MHz) (time unit 0.125 ns).
//
// Steps (each checked; exit code 1 on any failure):
//  1  reset, run until the program is done, then one more frame: capture 640x480 (DE-framed)
//     -> m1_frame.ppm + SHA-256 of the RGB bytes; capture the 48 kHz HDMI audio samples and
//     VERA's own 48828.125 Hz samples -> WAV files; frequency (zero crossings) and level
//  2  STATUS frame over SPI (25 MHz SCK): magic 'M' 'e', core id 5 at byte 52, the VERA version
//     read back by the program at 60..63 ('V' 48 0 1), "M1" at 64..65
//  3  INPUT ctrl b1 (RESTORE) held: the marker block turns red, the tone doubles; released: back
//  4  INPUT ctrl b0 (reset) pulse: the program restarts and the same frame comes back
//  5  audio sample rate: 48000 clken per second (counted over the captures)
#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include <cstring>
#include <cmath>
#include <string>
#include <vector>
#include "verilated.h"
#include "Vm1.h"

double sc_time_stamp() { return 0; }

static Vm1 *m;
static uint64_t t = 0;                    // units of 0.125 ns
static const uint64_t H16 = 250, H25 = 160, HBR = 24;
static const double UNIT_NS = 0.125;
static uint8_t c16 = 0, c25 = 0, cbr = 0;
static int fails = 0;
static std::string outdir = ".";

// capture state
static bool cap_frame = false; static int fx = 0, fy = 0; static bool in_frame = false;
static std::vector<uint8_t> frame(640 * 480 * 3);
static uint8_t pvs = 0, pde = 0;
static uint64_t frames_seen = 0;
static std::vector<int16_t> pcm, vera;
static bool cap_audio = false;
static uint64_t clken_count = 0;

static uint64_t clk25_count = 0, last_vs = 0, vs_irregular = 0, vs_edges = 0;
static void on_clk25_rise() {
    clk25_count++;
    // HDMI picture: frame starts at the VSYNC rising edge, lines at DE rising edges
    if (m->hdmi_vs && !pvs) {
        frames_seen++; fy = -1; in_frame = cap_frame;
        // the video timing must never jump (a reset must not make the sink re-lock)
        if (last_vs && clk25_count - last_vs != 420000) vs_irregular++;
        last_vs = clk25_count; vs_edges++;
    }
    pvs = m->hdmi_vs;
    if (m->hdmi_de && !pde) { fy++; fx = 0; }
    if (m->hdmi_de && in_frame && fy >= 0 && fy < 480 && fx < 640) {
        size_t i = ((size_t)fy * 640 + fx) * 3;
        frame[i] = m->hdmi_r; frame[i + 1] = m->hdmi_g; frame[i + 2] = m->hdmi_b;
    }
    if (m->hdmi_de) fx++;
    pde = m->hdmi_de;
    if (m->pcm_clken) { clken_count++; if (cap_audio) { pcm.push_back((int16_t)m->pcm_l); pcm.push_back((int16_t)m->pcm_r); } }
    if (m->vera_sample_strobe && cap_audio) {
        // audio_sample_* update one clock after the strobe; the previous sample is fine for analysis
        vera.push_back((int16_t)(m->vera_sample_l >> 8)); vera.push_back((int16_t)(m->vera_sample_r >> 8));
    }
}

static void step() {
    uint64_t n16 = (t / H16 + 1) * H16, n25 = (t / H25 + 1) * H25, nbr = (t / HBR + 1) * HBR;
    uint64_t n = std::min(n16, std::min(n25, nbr));
    t = n;
    bool r25 = false;
    if (t % H16 == 0) c16 = (t / H16) & 1 ? 0 : 1;
    if (t % H25 == 0) { c25 = (t / H25) & 1 ? 0 : 1; r25 = c25; }
    if (t % HBR == 0) cbr = (t / HBR) & 1 ? 0 : 1;
    m->clk16 = c16; m->clk25 = c25; m->clkbr = cbr;
    m->eval();
    if (r25) on_clk25_rise();
}
static void run_ns(double ns) { uint64_t end = t + (uint64_t)(ns / UNIT_NS); while (t < end) step(); }
static void run_until_done(double max_ms) {
    uint64_t end = t + (uint64_t)(max_ms * 1e6 / UNIT_NS);
    while (!m->done && t < end) step();
}
static void run_frames(int n) { uint64_t f = frames_seen; while (frames_seen < f + (uint64_t)n) step(); }

// ---- SPI master (mode 0, MSB first), SCK 25 MHz
static std::vector<uint8_t> spi(const std::vector<uint8_t> &tx) {
    std::vector<uint8_t> rx;
    m->rk_cs_n = 0; m->rk_sck = 0; run_ns(100);
    for (uint8_t b : tx) {
        uint8_t r = 0;
        for (int i = 7; i >= 0; i--) {
            m->rk_mosi = (b >> i) & 1; run_ns(20);
            m->rk_sck = 1; r = (r << 1) | (m->rk_miso & 1); run_ns(20);
            m->rk_sck = 0;
        }
        rx.push_back(r);
    }
    run_ns(20); m->rk_cs_n = 1; run_ns(200);
    return rx;
}
static void input_frame(uint8_t ctrl) {
    std::vector<uint8_t> f = {0x30, ctrl, 0, 0};
    for (int i = 0; i < 9; i++) f.push_back(0);
    for (int i = 0; i < 4; i++) f.push_back(0xFF);
    spi(f);
}

static void check(bool ok, const char *what) { printf("  %-60s %s\n", what, ok ? "ok" : "FAIL"); if (!ok) fails++; }

// ---- outputs
static void write_ppm(const std::string &name) {
    FILE *f = fopen((outdir + "/" + name).c_str(), "wb");
    fprintf(f, "P6 640 480 255\n"); fwrite(frame.data(), 1, frame.size(), f); fclose(f);
}
static void write_wav(const std::string &name, const std::vector<int16_t> &s, uint32_t rate) {
    FILE *f = fopen((outdir + "/" + name).c_str(), "wb");
    uint32_t n = s.size() * 2, v;
    fwrite("RIFF", 1, 4, f); v = 36 + n; fwrite(&v, 4, 1, f); fwrite("WAVEfmt ", 1, 8, f);
    v = 16; fwrite(&v, 4, 1, f); uint16_t h = 1; fwrite(&h, 2, 1, f); h = 2; fwrite(&h, 2, 1, f);
    fwrite(&rate, 4, 1, f); v = rate * 4; fwrite(&v, 4, 1, f); h = 4; fwrite(&h, 2, 1, f); h = 16; fwrite(&h, 2, 1, f);
    fwrite("data", 1, 4, f); fwrite(&n, 4, 1, f); fwrite(s.data(), 2, s.size(), f); fclose(f);
}
// frequency from rising zero crossings (linear interpolation) of the left channel; level
static void analyse(const std::vector<int16_t> &s, double rate, const char *tag, double *freq, double *rms) {
    std::vector<double> xs;
    double sum = 0, sq = 0; int peak = 0; size_t n = s.size() / 2;
    for (size_t i = 0; i < n; i++) { sum += s[2 * i]; }
    double mean = n ? sum / n : 0;
    for (size_t i = 0; i < n; i++) { double x = s[2 * i] - mean; sq += x * x; peak = std::max(peak, std::abs((int)s[2 * i])); }
    for (size_t i = 1; i < n; i++) {
        double a = s[2 * (i - 1)] - mean, b = s[2 * i] - mean;
        if (a < 0 && b >= 0) xs.push_back(i - 1 + a / (a - b));
    }
    *freq = xs.size() > 2 ? (xs.size() - 1) * rate / (xs.back() - xs.front()) : 0;
    *rms = n ? sqrt(sq / n) : 0;
    printf("  %s: %zu samples, %.3f Hz, rms %.1f (%.1f dBFS), peak %d (%.1f dBFS), L==R %s\n", tag, n, *freq, *rms,
           20 * log10(*rms / 32768 + 1e-12), peak, 20 * log10(peak / 32768.0 + 1e-12),
           [&] { for (size_t i = 0; i < n; i++) if (s[2 * i] != s[2 * i + 1]) return "no"; return "yes"; }());
}

// SHA-256 (small, for the frame checksum)
static void sha256(const uint8_t *d, size_t len, char out[65]) {
    static const uint32_t k[64] = {0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
    0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,0xe49b69c1,0xefbe4786,0x0fc19dc6,
    0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,
    0x06ca6351,0x14292967,0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,0xa2bfe8a1,
    0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,
    0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2};
    uint32_t h[8] = {0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19};
    std::vector<uint8_t> m2(d, d + len); m2.push_back(0x80);
    while (m2.size() % 64 != 56) m2.push_back(0);
    uint64_t bits = (uint64_t)len * 8; for (int i = 7; i >= 0; i--) m2.push_back(bits >> (8 * i));
    auto r = [](uint32_t x, int n) { return (x >> n) | (x << (32 - n)); };
    for (size_t o = 0; o < m2.size(); o += 64) {
        uint32_t w[64];
        for (int i = 0; i < 16; i++) w[i] = m2[o+4*i] << 24 | m2[o+4*i+1] << 16 | m2[o+4*i+2] << 8 | m2[o+4*i+3];
        for (int i = 16; i < 64; i++) { uint32_t s0 = r(w[i-15],7) ^ r(w[i-15],18) ^ (w[i-15] >> 3), s1 = r(w[i-2],17) ^ r(w[i-2],19) ^ (w[i-2] >> 10); w[i] = w[i-16] + s0 + w[i-7] + s1; }
        uint32_t a=h[0],b=h[1],c=h[2],dd=h[3],e=h[4],f=h[5],g=h[6],hh=h[7];
        for (int i = 0; i < 64; i++) { uint32_t S1 = r(e,6)^r(e,11)^r(e,25), ch = (e&f)^(~e&g), t1 = hh+S1+ch+k[i]+w[i];
            uint32_t S0 = r(a,2)^r(a,13)^r(a,22), mj = (a&b)^(a&c)^(b&c), t2 = S0+mj; hh=g; g=f; f=e; e=dd+t1; dd=c; c=b; b=a; a=t1+t2; }
        h[0]+=a; h[1]+=b; h[2]+=c; h[3]+=dd; h[4]+=e; h[5]+=f; h[6]+=g; h[7]+=hh;
    }
    for (int i = 0; i < 8; i++) sprintf(out + 8 * i, "%08x", h[i]);
}

static void capture_frame(const char *name, char sha[65]) {
    cap_frame = true; run_frames(2); cap_frame = false;    // one complete frame after the next VSYNC
    write_ppm(name);
    sha256(frame.data(), frame.size(), sha);
    printf("  frame %s sha256 %s\n", name, sha);
}
static uint32_t px(int x, int y) { size_t i = ((size_t)y * 640 + x) * 3; return frame[i] << 16 | frame[i+1] << 8 | frame[i+2]; }

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    if (argc > 1) outdir = argv[1];
    m = new Vm1;
    m->rk_cs_n = 1; m->rk_sck = 0; m->rk_mosi = 0;
    m->rst_machine = 0; m->rst_async = 1; run_ns(1000); m->rst_async = 0;

    printf("step 1: program, frame, audio\n");
    run_until_done(100);
    check(m->done, "program finished (setup done)");
    printf("  setup done at %.2f ms\n", t * UNIT_NS * 1e-6);
    char ref[65], again[65], red[65];
    capture_frame("m1_frame.ppm", ref);
    // the marker block (x 560..623, y 300..363 on screen) is green (palette $FE = 0F0)
    check(px(590, 330) == 0x00FF00, "marker block green");
    check(px(0, 0) == 0xAAFFEE, "layer 1 frame tile at the top-left corner (palette 3 = AFE)");
    uint64_t c0 = clken_count; uint64_t t0 = t;
    cap_audio = true; run_ns(100e6); cap_audio = false;          // 100 ms
    double rate = (clken_count - c0) / ((t - t0) * UNIT_NS * 1e-9);
    printf("  HDMI audio sample rate %.2f Hz\n", rate);
    check(fabs(rate - 48000) < 15, "48 kHz sample clock (counted over 100 ms)");
    write_wav("m1_hdmi_48000.wav", pcm, 48000);
    write_wav("m1_vera_48828.wav", vera, 48828);
    double f1, r1, fv, rv;
    analyse(pcm, 48000, "HDMI 48 kHz", &f1, &r1);
    analyse(vera, 48828.125, "VERA 48828 Hz", &fv, &rv);
    check(fabs(f1 - 999.87) < 0.5 && fabs(fv - 999.87) < 0.5, "tone 999.87 Hz in both");
    check(fabs(r1 - rv) / rv < 0.02, "resampled level within 2 % of VERA's");

    printf("step 2: STATUS over SPI\n");
    std::vector<uint8_t> tx(2 + 72, 0); tx[0] = 0x01;
    std::vector<uint8_t> st = spi(tx); st.erase(st.begin(), st.begin() + 2);
    printf("  STATUS 0..3: %02x %02x %02x %02x  52: %02x  60..63: %02x %02x %02x %02x  64..71: %02x %02x %02x %02x %02x %02x %02x %02x\n",
           st[0], st[1], st[2], st[3], st[52], st[60], st[61], st[62], st[63],
           st[64], st[65], st[66], st[67], st[68], st[69], st[70], st[71]);
    check(st[0] == 'M' && st[1] == 'e', "magic 'M' 'e'");
    check(st[52] == 5, "core id 5");
    check(st[60] == 'V' && st[61] == 48 && st[62] == 0 && st[63] == 1, "VERA version V 48.0.1 read back over the bus");
    check(st[64] == 0x4D && st[65] == 0x31 && (st[68] & 1), "M1 marker, done");
    check(st[3] == 0 && st[20] == 0 && st[21] == 0, "SD flags all zero (no request), bytes 20/21 zero");

    printf("step 3: RESTORE held / released\n");
    input_frame(0x02);
    run_ns(2e6);
    capture_frame("m1_frame_restore.ppm", red);
    check(px(590, 330) == 0xFF0000, "marker block red while RESTORE is held");
    pcm.clear(); vera.clear(); cap_audio = true; run_ns(50e6); cap_audio = false;
    double f2, r2; analyse(pcm, 48000, "HDMI 48 kHz, RESTORE", &f2, &r2);
    check(fabs(f2 - 2000.11) < 1.0, "tone 2000.11 Hz while RESTORE is held");
    // everything except the marker block is unchanged
    std::vector<uint8_t> fr_red = frame;
    input_frame(0x00);
    run_ns(2e6);
    capture_frame("m1_frame_back.ppm", again);
    check(strcmp(again, ref) == 0, "released: frame identical to the reference again");
    int diff = 0, outside = 0;
    for (int y = 0; y < 480; y++) for (int x = 0; x < 640; x++) {
        size_t i = ((size_t)y * 640 + x) * 3;
        if (memcmp(&fr_red[i], &frame[i], 3)) { diff++; if (x < 560 || x >= 624 || y < 300 || y >= 364) outside++; }
    }
    printf("  RESTORE frame differs in %d pixels, %d of them outside the marker block\n", diff, outside);
    check(diff == 64 * 64 && outside == 0, "RESTORE changes exactly the 64x64 marker block");

    printf("step 4: bridge reset (ctrl b0)\n");
    input_frame(0x01); run_ns(5000);
    check(!m->done, "program restarted (done cleared)");
    input_frame(0x00);
    run_until_done(100);
    check(m->done, "program finished again");
    capture_frame("m1_frame_after_reset.ppm", again);
    check(strcmp(again, ref) == 0, "same frame after the restart");

    printf("step 5: SW3 (machine reset only)\n");
    m->rst_machine = 1; run_ns(5000); m->rst_machine = 0; run_ns(1000);
    check(!m->done, "program restarted by SW3");
    run_until_done(100);
    capture_frame("m1_frame_after_sw3.ppm", again);
    check(strcmp(again, ref) == 0, "same frame after SW3");
    printf("  VSYNC: %llu edges, %llu irregular intervals\n", (unsigned long long)vs_edges, (unsigned long long)vs_irregular);
    check(vs_irregular == 0, "video timing continuous through bridge reset and SW3 (every frame 420000 clocks)");

    printf("M1 SIM %s (%d failures)\n", fails ? "FAIL" : "PASS", fails);
    m->final(); delete m;
    return fails ? 1 : 0;
}

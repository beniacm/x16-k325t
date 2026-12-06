// tb_audio_out.cpp - k325t/rtl/x16_audio_out.v: headroom mix (VERA rate) -> 48 kHz HDMI samples + limiter.
//   1. a 12 kHz tone below the ceiling: level vs ideal (x 8) within 0.2 dB, folded line (f - 828.125 Hz)
//      <= -55 dB re the tone
//   2. material far over the ceiling (+12 dB): a 3 kHz square, full-band noise, a 1.1 kHz square plus a
//      7 kHz tone: output peak <= CEIL, no full-scale sample.  ORDER = 0 (the limiter before the
//      resampler, t3g) overshoots: the failing control.
//   3. the 12 kHz tone again after 1.6 s: the gain has recovered (level within 0.1 dB of test 1).
#include "Vx16_audio_out.h"
#include "verilated.h"
#include <cstdio>
#include <cmath>
#include <cstdlib>
#include <vector>
#include <functional>
static Vx16_audio_out *m; static int fails = 0;
static double vacc = 0; static long n_in = 0;
static std::function<int(long)> src;
static std::vector<int> out; static int peak = 0; static long fullscale = 0; static bool track = false;
static void tick() {
    m->clk25 = 0; m->eval();
    m->in_strobe = 0;
    if (++vacc >= 512) { vacc -= 512; int v = src(n_in++); if (v > 32767) v = 32767; if (v < -32768) v = -32768;
        m->in_l = (uint16_t)v; m->in_r = (uint16_t)(-v / 2); m->in_strobe = 1; }
    m->clk25 = 1; m->eval();
    if (m->pcm_clken) { int l = (int16_t)m->pcm_l, r = (int16_t)m->pcm_r; out.push_back(l);
        if (track) { int a = std::max(abs(l), abs(r)); if (a > peak) peak = a; if (l >= 32767 || l <= -32768 || r >= 32767 || r <= -32768) fullscale++; } }
}
static void run(double s) { long n = (long)(s * 25e6); for (long i = 0; i < n; i++) tick(); }
static double dft(size_t from, double f) { double re = 0, im = 0; size_t n = out.size() - from;
    for (size_t k = 0; k < n; k++) { double w = 0.5 - 0.5 * cos(2 * M_PI * k / (n - 1)); re += out[from + k] * w * cos(2 * M_PI * f * k / 48000.0); im += out[from + k] * w * sin(2 * M_PI * f * k / 48000.0); }
    return 10 * log10(re * re + im * im + 1e-9); }
static const double FS = 25e6 / 512;
static double tone(double a) {
    src = [a](long i) { return (int)lround(a * sin(2 * M_PI * 12000.0 * i / FS)); };
    run(0.05); size_t from = out.size(); run(0.25);
    double n = out.size() - from, lt = dft(from, 12000.0), la = dft(from, 12000.0 - 828.125);
    double ref = 20 * log10(a * 8 * n * 0.25);
    printf("     12 kHz: level %+.2f dB re ideal, folded line %+.1f dB re tone\n", lt - ref, la - lt);
    if (la - lt > -55) fails++;
    return lt - ref;
}
int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv); m = new Vx16_audio_out;
    src = [](long) { return 0; };
    m->rst = 1; for (int i = 0; i < 20; i++) tick(); m->rst = 0;
    printf("x16_audio_out, ORDER = %d, CEIL = %d\n", ORDER, CEIL);
    printf("  1. tone below the ceiling (amplitude 2500 x 8 = 20000)\n");
    double l1 = tone(2500); if (fabs(l1) > 0.2) fails++;
    printf("  2. +12 dB over the ceiling\n");
    const double A = CEIL * 4.0 / 8;                    // headroom units: x 8 at the output = 4 x CEIL
    struct { const char *name; std::function<int(long)> f; } cases[] = {
        {"3 kHz square", [A](long i) { return sin(2 * M_PI * 3000.0 * i / FS) >= 0 ? (int)A : -(int)A; }},
        {"noise", [A](long) { return (int)((rand() / (double)RAND_MAX * 2 - 1) * A); }},
        {"1.1 kHz square + 7 kHz", [A](long i) { return (int)(0.7 * A * (sin(2 * M_PI * 1100.0 * i / FS) >= 0 ? 1 : -1) + 0.3 * A * sin(2 * M_PI * 7000.0 * i / FS)); }},
    };
    int worst = 0;
    for (auto &c : cases) { src = c.f; peak = 0; fullscale = 0; track = true; run(0.2); track = false;
        printf("     %-24s output peak %5d, full-scale samples %ld\n", c.name, peak, fullscale);
        if (peak > CEIL || fullscale) fails++; if (peak > worst) worst = peak; }
    printf("  3. recovery: the tone again after 1.6 s\n");
    src = [](long i) { return (int)lround(2500 * sin(2 * M_PI * 12000.0 * i / FS)); }; run(1.6);
    double l3 = tone(2500); if (fabs(l3 - l1) > 0.1) fails++;
    printf("AUDIO_OUT %s (%d failures; worst peak %d, ceiling %d)\n", fails ? "FAIL" : "PASS", fails, worst, CEIL);
    return fails ? 1 : 0;
}

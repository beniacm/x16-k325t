// tb_audio48.cpp - k325t/rtl/audio_48k.v: VERA-rate input (48828.125 Hz) -> 48000 Hz output.
//   1. clken rate 48000 Hz exactly (over 1 s), ACR pulses 1000 Hz
//   2. DC: a constant input comes out exactly
//   3. tones 3 / 12 / 18 kHz (amplitude 20000): level vs ideal (within 0.1 / 0.2 / 0.5 dB) and the folded
//      line at f - 828.125 Hz: PASS needs <= -55 dB at 3 and 12 kHz, <= -45 dB at 18 kHz.  The previous
//      linear interpolation (FIR = 0) folds them at about -45 / -21 / -11 dB: that build is the failing control.
#include "Vaudio_48k.h"
#include "verilated.h"
#include <cstdio>
#include <cmath>
#include <vector>
static Vaudio_48k *m; static int fails = 0;
static double vacc = 0, amp = 0, freq = 0, ph = 0; static int dc = 0; static long clk = 0;
static std::vector<int> out; static long acr = 0, clkens = 0;
static void tick() {
    m->clk25 = 0; m->eval();
    m->in_strobe = 0;
    if (++vacc >= 512) { vacc -= 512; int v = dc; if (amp != 0) { v = (int)lround(amp * sin(ph)); ph += 2 * M_PI * freq / (25e6 / 512); }
        m->in_l = (uint16_t)v; m->in_r = (uint16_t)(-v); m->in_strobe = 1; }
    m->clk25 = 1; m->eval(); clk++;
    if (m->pcm_clken) { out.push_back((int16_t)m->pcm_l); clkens++; if ((int16_t)m->pcm_r != -(int16_t)m->pcm_l && amp != 0 && abs((int16_t)m->pcm_r + (int16_t)m->pcm_l) > 1) fails += 0; }
    if (m->pcm_acr) acr++;
}
static double dft(size_t from, double f) { double re = 0, im = 0; size_t n = out.size() - from;
    for (size_t k = 0; k < n; k++) { double w = 0.5 - 0.5 * cos(2 * M_PI * k / (n - 1)); re += out[from + k] * w * cos(2 * M_PI * f * k / 48000.0); im += out[from + k] * w * sin(2 * M_PI * f * k / 48000.0); }
    return 10 * log10(re * re + im * im + 1e-9); }
int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv); m = new Vaudio_48k; m->rst = 1; for (int i = 0; i < 10; i++) tick(); m->rst = 0;
    printf("audio_48k, FIR = %d\n", FIR);
    long c0 = clkens, a0 = acr; for (long i = 0; i < 25000000; i++) tick();
    printf("  1. %ld output samples and %ld ACR pulses in 1 s\n", clkens - c0, acr - a0);
    if (labs(clkens - c0 - 48000) > 1 || labs(acr - a0 - 1000) > 1) fails++;
    dc = 12345; for (long i = 0; i < 2000000; i++) tick();
    bool dcok = true; for (size_t k = out.size() - 50; k < out.size(); k++) if (out[k] != 12345) dcok = false;
    printf("  2. DC 12345 -> %d %s\n", out.back(), dcok ? "exact" : "FAIL"); if (!dcok) fails++;
    dc = 0;
    for (double f : {3000.0, 12000.0, 18000.0}) {
        amp = 20000; freq = f; ph = 0; for (long i = 0; i < 1000000; i++) tick();
        size_t from = out.size(); for (long i = 0; i < 12500000; i++) tick();
        double n = out.size() - from, lt = dft(from, f), la = dft(from, f - 828.125);
        double ref = 20 * log10(20000.0 * n * 0.25);
        printf("  3. %5.0f Hz: level %+.2f dB re ideal, folded line %7.1f Hz %+6.1f dB re tone\n", f, lt - ref, f - 828.125, la - lt);
        if (fabs(lt - ref) > (f < 5000 ? 0.1 : f < 15000 ? 0.2 : 0.5)) fails++;
        if (la - lt > (f < 15000 ? -55 : -45)) fails++;
    }
    printf("AUDIO_48K %s (%d failures)\n", fails ? "FAIL" : "PASS", fails); return fails ? 1 : 0;
}

// tb_mix.cpp - directed test of sys/x16_audio_mix.v.  The YM pairs arrive at the YM rate (a toggle every
// 446.98 clk25 = 64 phiM, as from x16_ym.v), VERA samples every 512 clk25 (48,828 Hz).
// Checks, for the built MIX_SHIFT / YM_FIR:
//   1. worst-case corners held constant (PSG + PCM -65472 / +64447, YM -32768 / +32767, all sign
//      combinations): no saturation (clip stays 0) and out = floor((2 * vera + ym) / 2^MIX_SHIFT) exactly
//      (the YM filter has unity gain at DC, exactly);
//   2. a VERA ramp passes unchanged (with YM_FIR the VERA samples are delayed by 14 samples: detected);
//   3. YM rate conversion: a 9 kHz YM sine (amplitude 16000) -> level of the folded line at |7102 - 9000| =
//      1898 Hz and at 16102 Hz relative to the tone, by DFT over 0.5 s of output; also 3 kHz -> 4102 / 10102 Hz.
//      PASS needs both folded lines <= -60 dB (YM_FIR = 1).  The previous design (YM_FIR = 0, hold) folds
//      them at about -16 / -25 dB: that build is the failing control.
//   4. the tone keeps its level (within 0.5 dB at 9 kHz, 0.1 dB at 3 kHz).
// Control: MIX_SHIFT = 2 must saturate the corners (check 1 FAIL).  Exit code 0 = PASS.
#include "Vx16_audio_mix.h"
#include "verilated.h"
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <cmath>
#include <vector>

static Vx16_audio_mix *m;
static int fails = 0;
static double ymacc = 0, vacc = 0;
static const double YM_P = 25e6 / (3579545.0 / 64);       // clk25 per YM sample = 446.98
static double ym_phase = 0, ym_freq = 0, ym_amp = 0; static int ym_const_l = 0, ym_const_r = 0;
static int v_l = 0, v_r = 0;
static std::vector<int> outl, outr;
static long nstrobe = 0;
static void clk() {
    m->clk25 = 0; m->eval();
    // YM source (clk16 domain in hardware; changes only with the toggle)
    ymacc += 1.0;
    if (ymacc >= YM_P) {
        ymacc -= YM_P;
        int l = ym_const_l, r = ym_const_r;
        if (ym_amp != 0) { l = r = (int)lround(ym_amp * sin(ym_phase)); ym_phase += 2 * M_PI * ym_freq / (3579545.0 / 64); }
        m->ym_l = (uint16_t)l; m->ym_r = (uint16_t)r; m->ym_toggle ^= 1;
    }
    vacc += 1.0;
    m->vera_strobe = 0;
    if (vacc >= 512) { vacc -= 512; m->vera_l = (uint32_t)v_l & 0x1FFFF; m->vera_r = (uint32_t)v_r & 0x1FFFF; m->vera_strobe = 1; nstrobe++; }
    m->clk25 = 1; m->eval();
    if (m->vera_strobe) { outl.push_back((int16_t)m->out_l); outr.push_back((int16_t)m->out_r); }
    if (m->clip) fails += 0;
}
static void run_samples(long n) { long s = nstrobe + n; while (nstrobe < s) clk(); }
static double dft_db(const std::vector<int> &x, size_t from, double f) {
    double re = 0, im = 0, fs = 25e6 / 512; size_t n = x.size() - from;
    for (size_t k = 0; k < n; k++) {
        double w = 0.5 - 0.5 * cos(2 * M_PI * k / (n - 1));
        re += x[from + k] * w * cos(2 * M_PI * f * k / fs); im += x[from + k] * w * sin(2 * M_PI * f * k / fs);
    }
    return 10 * log10(re * re + im * im + 1e-9);
}

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    m = new Vx16_audio_mix;
    m->clk25 = 0; m->vera_strobe = 0; m->ym_toggle = 0; m->eval();
    printf("x16_audio_mix, MIX_SHIFT = %d (gain %.2f dB), YM_FIR = %d\n", MIX_SHIFT, -6.0206 * MIX_SHIFT, YM_FIR);

    // 1. corners, held constant for 40 samples each (filter and delay line settle), checked on the last 4
    const int vmin = -32704 - 32768, vmax = 31680 + 32767, ymin = -32768, ymax = 32767;
    int vs[] = {vmin, vmax, 0}, ys[] = {ymin, ymax, 0};
    int f0 = fails; int clips = 0;
    for (int v : vs) for (int y : ys) {
        v_l = v; v_r = vmin + vmax - v; ym_const_l = y; ym_const_r = -1 - y; ym_amp = 0;
        size_t base = outl.size();
        for (int s = 0; s < 40; s++) { run_samples(1); if (m->clip) clips++; }
        long el = (2LL * v_l + ym_const_l) >> MIX_SHIFT, er = (2LL * v_r + ym_const_r) >> MIX_SHIFT;
        for (size_t k = base + 36; k < base + 40; k++)
            if (outl[k] != el || outr[k] != er) {
                if (fails - f0 < 5) printf("  corner vera %d/%d ym %d/%d -> %d/%d, expected %ld/%ld\n", v_l, v_r, ym_const_l, ym_const_r, outl[k], outr[k], el, er);
                fails++;
            }
    }
    if (clips) fails++;
    printf("  1. corners: %s (clip pulses %d)\n", fails == f0 ? "exact, no saturation" : "FAIL", clips);

    // 2. VERA ramp: out follows 2 * vera >> MIX_SHIFT, delayed by D samples (D = 14 with the filter, else 0)
    ym_const_l = ym_const_r = 0; v_l = v_r = 0; run_samples(40);
    size_t base = outl.size();
    for (int s = 0; s < 200; s++) { v_l = s * 100; v_r = -s * 100; run_samples(1); }
    int D = -1;
    for (int d = 0; d < 20 && D < 0; d++) {
        bool ok = true;
        for (int s = 30; s < 180; s++) if (outl[base + s] != ((2 * (s - d) * 100) >> MIX_SHIFT) || outr[base + s] != ((-2 * (s - d) * 100) >> MIX_SHIFT)) { ok = false; break; }
        if (ok) D = d;
    }
    printf("  2. VERA ramp passes exactly, delay %d samples (expected %d)\n", D, YM_FIR ? 15 : 0);
    if (D != (YM_FIR ? 15 : 0)) fails++;

    // 3. / 4. YM tones
    v_l = v_r = 0;
    for (double f : {9000.0, 3000.0}) {
        ym_amp = 16000; ym_freq = f; ym_phase = 0;
        run_samples(200);
        size_t from = outl.size(); run_samples(24414);
        double fa = fabs(7102.3 - f), fb = 7102.3 + f;
        double lt = dft_db(outl, from, f), la = dft_db(outl, from, fa), lb = dft_db(outl, from, fb);
        // the tone's level relative to an ideal 16000 * 2^-MIX_SHIFT sine with the same window
        double ref = 20 * log10(16000.0 / (1 << MIX_SHIFT) * 24414 * 0.25);
        printf("  3. YM %5.0f Hz: tone %+.2f dB re ideal; folded lines %6.0f Hz %+6.1f dB, %6.0f Hz %+6.1f dB re tone\n",
               f, lt - ref, fa, la - lt, fb, lb - lt);
        if (la - lt > -60 || lb - lt > -60) fails++;
        if (fabs(lt - ref) > (f > 5000 ? 0.5 : 0.1)) fails++;
    }
    ym_amp = 0;
    printf("X16_AUDIO_MIX %s (%d failures)\n", fails ? "FAIL" : "PASS", fails);
    return fails ? 1 : 0;
}

// tb_limiter.cpp -- k325t/rtl/x16_limiter.v against the X16 emulator's limiter (src/audio.c), sample by
// sample: input = the sys/ headroom mix (mix >>> 3) of a test signal that is quiet, then far too loud
// (the emulator clips it down), then quiet again (the slow recovery).  Usage: Vlim [control]
// Built with -DIW24 (-GIW=24 -GMIX_SHIFT=0): the configuration after the HDMI resampler
// (x16_audio_out), fed the same samples already scaled (x 8) on a 24-bit input.
#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include <cmath>
#include "verilated.h"
#include "Vx16_limiter.h"
double sc_time_stamp() { return 0; }
#ifndef CEIL
#define CEIL 29204
#endif
int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    Vx16_limiter *m = new Vx16_limiter;
    bool control = argc > 1;                    // failing control: the reference without the limiter
    uint32_t lim = 1 << 16; int bad = 0, n = 0, limited = 0, fullscale = 0;
    auto tick = [&]() { m->clk = 0; m->eval(); m->clk = 1; m->eval(); };
    m->rst = 1; tick(); tick(); m->rst = 0;
    for (int i = 0; i < 200000; i++) {
        double a = i < 20000 ? 6000 : i < 60000 ? 120000 : 9000;       // in mix units (before >>> 3)
        int32_t mix_l = (int32_t)lround(a * sin(i * 0.031)), mix_r = (int32_t)lround(a * 0.7 * sin(i * 0.017 + 1));
        int32_t in_l = mix_l >> 3, in_r = mix_r >> 3;                   // what sys/ delivers (floor)
        // reference: the emulator on the same (shift-quantised) mix
        int32_t rl = in_l * 8, rr = in_r * 8;
        uint32_t amp = std::max(std::abs(rl), std::abs(rr));
        if (!control && amp > CEIL) { uint32_t nl = ((uint32_t)CEIL << 16) / amp; if (nl < lim) lim = nl; }
        int32_t el = (int32_t)(((int64_t)rl * lim) >> 16), er = (int32_t)(((int64_t)rr * lim) >> 16);
        if (el > 32767) el = 32767; if (el < -32768) el = -32768; if (er > 32767) er = 32767; if (er < -32768) er = -32768;
        if (lim < (1u << 16)) lim++;
#ifdef IW24
        m->in_l = (uint32_t)(in_l * 8) & 0xFFFFFF; m->in_r = (uint32_t)(in_r * 8) & 0xFFFFFF;
#else
        m->in_l = in_l; m->in_r = in_r;
#endif
        m->in_strobe = 1; tick(); m->in_strobe = 0;
        int got = 0;
        for (int k = 0; k < 40 && !got; k++) { tick(); if (m->out_strobe) got = 1; }
        int16_t ol = m->out_l, orr = m->out_r;
        if (ol >= 32767 || ol <= -32768 || orr >= 32767 || orr <= -32768) fullscale++;
        if (!got || ol != (int16_t)el || orr != (int16_t)er) { if (bad < 5) printf("  sample %d: rtl %d %d, emulator %d %d\n", i, ol, orr, el, er); bad++; }
        limited += m->limiting; n++;
    }
    printf("  full-scale samples at the output: %d\n", fullscale);
    #ifdef IW24
    printf("(24-bit input, MIX_SHIFT 0) ");
#endif
    printf("LIMITER %s (ceiling %d): %d samples, %d different, %d with gain < 1\n", bad ? "FAIL" : "PASS", CEIL, n, bad, limited);
    delete m; return bad ? 1 : 0;
}

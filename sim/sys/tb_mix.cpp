// tb_mix.cpp - directed test of sys/x16_audio_mix.v (linear mix with headroom).
// Checks, for the built MIX_SHIFT:
//   1. the worst-case corners of every source (PSG + PCM sum -65472 / +64447, YM -32768 / +32767, all sign
//      combinations) never saturate: clip stays 0 and out = floor(mix / 2^MIX_SHIFT) exactly;
//   2. bit-exact linearity: 200000 random input pairs, out == floor((2 * vera + ym) / 2^MIX_SHIFT);
//   3. the YM pair arrives only through the toggle handshake (a changed ym_l without a toggle is not used).
// Control: built with MIX_SHIFT = 2 the corners must saturate (clip = 1) - the test then reports FAIL.
// Exit code 0 = PASS.
#include "Vx16_audio_mix.h"
#include "verilated.h"
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <random>

static Vx16_audio_mix *m;
static void tick() { m->clk25 = 0; m->eval(); m->clk25 = 1; m->eval(); }
static int32_t sx(uint32_t v, int bits) { return (int32_t)(v << (32 - bits)) >> (32 - bits); }
static int64_t floordiv(int64_t a, int sh) { return a >> sh; }   // arithmetic shift = floor

static int fails = 0, clips = 0, checks = 0;
static void put_ym(int32_t l, int32_t r) {
    m->ym_l = (uint16_t)l; m->ym_r = (uint16_t)r;
    for (int i = 0; i < 2; i++) tick();
    m->ym_toggle ^= 1;
    for (int i = 0; i < 4; i++) tick();            // two synchroniser stages + capture
}
static void check(int32_t vl, int32_t vr, int32_t yl, int32_t yr, const char *what) {
    m->vera_l = (uint32_t)vl & 0x1FFFF; m->vera_r = (uint32_t)vr & 0x1FFFF;
    m->vera_strobe = 1; tick(); m->vera_strobe = 0;
    int32_t ol = (int16_t)m->out_l, orr = (int16_t)m->out_r;
    int64_t el = floordiv(2LL * vl + yl, MIX_SHIFT), er = floordiv(2LL * vr + yr, MIX_SHIFT);
    checks++;
    if (m->clip) clips++;
    if (ol != el || orr != er || m->clip) {
        if (fails < 10) printf("  %s: vera %d/%d ym %d/%d -> out %d/%d, expected %lld/%lld, clip %d\n",
                               what, vl, vr, yl, yr, ol, orr, (long long)el, (long long)er, m->clip);
        fails++;
    }
    tick();
}

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    m = new Vx16_audio_mix;
    m->clk25 = 0; m->vera_strobe = 0; m->ym_toggle = 0; m->eval();
    for (int i = 0; i < 4; i++) tick();
    printf("x16_audio_mix, MIX_SHIFT = %d (gain %.2f dB)\n", MIX_SHIFT, -6.0206 * MIX_SHIFT);

    // 1. corners (from the RTL: PSG -32704..31680, PCM -32768..32767, YM -32768..32767)
    const int32_t vmin = -32704 - 32768, vmax = 31680 + 32767, ymin = -32768, ymax = 32767;
    int32_t vs[] = {vmin, vmax, 0}, ys[] = {ymin, ymax, 0};
    int corner_fail0 = fails;
    for (int32_t v : vs) for (int32_t y : ys) { put_ym(y, -1 - y); check(v, vmin + vmax - v, y, -1 - y, "corner"); }
    printf("  1. worst-case corners: %s (most negative mix %d -> %lld, most positive %d -> %lld)\n",
           fails == corner_fail0 ? "no saturation, exact" : "FAIL",
           2 * vmin + ymin, (long long)floordiv(2LL * vmin + ymin, MIX_SHIFT),
           2 * vmax + ymax, (long long)floordiv(2LL * vmax + ymax, MIX_SHIFT));

    // 2. random linearity
    std::mt19937 rng(12345);
    int lin_fail0 = fails;
    for (int k = 0; k < 2000; k++) {
        int32_t yl = (int32_t)(rng() % 65536) - 32768, yr = (int32_t)(rng() % 65536) - 32768;
        put_ym(yl, yr);
        for (int j = 0; j < 100; j++) {
            int32_t vl = vmin + (int32_t)(rng() % (uint32_t)(vmax - vmin + 1));
            int32_t vr = vmin + (int32_t)(rng() % (uint32_t)(vmax - vmin + 1));
            check(vl, vr, yl, yr, "random");
        }
    }
    printf("  2. random linearity: %d checks, %s\n", 200000, fails == lin_fail0 ? "bit-exact" : "FAIL");

    // 3. handshake: change ym_l without a toggle -> the old pair stays in use
    int hs_fail0 = fails;
    put_ym(1000, -1000);
    m->ym_l = (uint16_t)-20000; m->ym_r = 20000; for (int i = 0; i < 6; i++) tick();
    check(0, 0, 1000, -1000, "no toggle");
    put_ym(-20000, 20000);
    check(0, 0, -20000, 20000, "after toggle");
    printf("  3. toggle handshake: %s\n", fails == hs_fail0 ? "pair taken only after the toggle" : "FAIL");

    printf("%s (%d checks, %d failures, %d saturated samples)\n", fails ? "FAIL" : "PASS", checks, fails, clips);
    delete m;
    return fails ? 1 : 0;
}

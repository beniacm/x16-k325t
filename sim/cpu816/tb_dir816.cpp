// tb_dir816.cpp: directed interrupt / mode-switch tests for P65C816 (x16-k325t, criteria row S2).
// usage: Vp65c816_dir <dir816.b0> <dir816.b1>     (sim/cpu816/dir/dir816.s assembled with cl65, see run_dir.sh)
// Memory: flat 16 MB, bank 0 $8000-$FFFF from .b0, bank 1 $8000-$8FFF from .b1, RAM elsewhere (0).
// One clock = one bus cycle (CE = 1), as tb_sst816.cpp.  Bench port $00:F000 (see dir816.s).
// Expectations (W65C816S data sheet, ch. 7 / table 5-7): per interrupt entry exactly two vector-read cycles
// with VPB low at VEC / VEC+1 (bank 0); pushes before them: native PBR PCH PCL P at S..S-3 (bank 0), emulation
// PCH PCL P at $01S..; pushed B (emulation) = 1 for BRK, 0 for IRQ / NMI; in the handler's first fetch I = 1,
// D = 0, PBR = 0, E unchanged; RTI returns to the pushed address with the pushed P (emulation: bits 5, 4 = 1).
// Return address: IRQ / NMI = the address of the aborted fetch; BRK / COP = opcode address + 2.
#include "Vp65c816_dir.h"
#include "verilated.h"
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <string>
#include <vector>

static Vp65c816_dir *cpu;
static std::vector<uint8_t> mem(1 << 24, 0);
static int fails = 0;
static void check(bool ok, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
static void check(bool ok, const char *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    printf(ok ? "  ok   " : "  FAIL "); vprintf(fmt, ap); printf("\n");
    va_end(ap); if (!ok) fails++;
}

enum Kind { IRQ, NMI, BRK, COP };
static const char *kname[] = {"IRQ", "NMI", "BRK", "COP"};
struct Exp { int step; Kind k; bool native; uint16_t vec; };
static const Exp exps[] = {
    {1, IRQ, false, 0xFFFE}, {2, NMI, false, 0xFFFA}, {3, BRK, false, 0xFFFE}, {4, COP, false, 0xFFF4},
    {5, IRQ, false, 0xFFFE}, {7, IRQ, false, 0xFFFE}, {8, NMI, false, 0xFFFA},
    {10, IRQ, true, 0xFFEE}, {11, NMI, true, 0xFFEA}, {12, BRK, true, 0xFFE6}, {13, COP, true, 0xFFE4},
};
static const int nexp = sizeof exps / sizeof exps[0];

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    if (argc < 3) { fprintf(stderr, "usage: %s b0 b1\n", argv[0]); return 2; }
    { FILE *f = fopen(argv[1], "rb"); if (!f || fread(&mem[0x8000], 1, 0x8000, f) != 0x8000) { fprintf(stderr, "b0\n"); return 2; } fclose(f); }
    { FILE *f = fopen(argv[2], "rb"); if (!f || fread(&mem[0x18000], 1, 0x1000, f) != 0x1000) { fprintf(stderr, "b1\n"); return 2; } fclose(f); }
    cpu = new Vp65c816_dir;
    cpu->CE = 1; cpu->RDY_IN = 1; cpu->NMI_N = 1; cpu->IRQ_N = 1; cpu->ABORT_N = 1; cpu->D_IN = 0;
    cpu->RST_N = 0; for (int i = 0; i < 4; i++) { cpu->CLK = 0; cpu->eval(); cpu->CLK = 1; cpu->eval(); }
    cpu->RST_N = 1;

    int step = 0, ev = 0, irq_delay = -1, nmi_low = 0;
    bool irq_low = false, nmi_hold = false, done = false;
    // event tracking
    uint32_t last_fetch = 0; uint8_t last_fetch_op = 0;
    std::vector<std::pair<uint32_t, uint8_t>> writes;     // writes since the last opcode fetch
    int vpb_run = 0; uint32_t vpb_a[4];
    enum { IDLE, VECT, HANDLER, AFTER_RTI } st = IDLE;
    uint32_t ret = 0; uint8_t pushed_p = 0; const Exp *cur = nullptr;
    int step_vpb[32] = {0}, events_in_step[32] = {0};
    long cyc = 0;
    for (; cyc < 200000 && !done; cyc++) {
        cpu->CLK = 0; cpu->eval();
        uint32_t a = cpu->A_OUT & 0xFFFFFF; bool we = !cpu->WE, vda = cpu->VDA, vpa = cpu->VPA, vpb = !cpu->VPB;
        bool fetch = vda && vpa && !we;
        uint8_t din = 0, dout = 0;
        if (!we) din = mem[a];
        cpu->D_IN = din; cpu->eval();
        if (we) {
            dout = cpu->D_OUT;
            if (a == 0xF000) {
                switch (dout) {
                case 1: irq_low = true; break;
                case 2: irq_low = false; break;
                case 3: nmi_low = 3; break;
                case 4: nmi_hold = true; break;
                case 5: nmi_hold = false; break;
                case 6: irq_delay = 40; break;
                case 0xFF: done = true; break;
                default: if (dout >= 0xE0) check(false, "program check %d failed (step %d)", dout - 0xE0, step);
                }
            } else if (a == 0xF001) { step = dout; printf("step %d (cycle %ld)\n", step, cyc); }
            else mem[a] = dout;
            writes.push_back({a, dout});
        }
        if (vpb) { if (step < 32) step_vpb[step]++; }
        // ---- interrupt entry
        if (vpb && (vda || vpa) && !we) {
            if (vpb_run < 4) vpb_a[vpb_run] = a;
            vpb_run++;
        } else if (vpb_run) {
            // the vector fetch ended with the previous cycle
            if (vpb_a[0] == 0xFFFC) { printf(" reset vector read\n"); }
            else if (ev >= nexp) check(false, "unexpected interrupt entry (vector %06x) in step %d", vpb_a[0], step);
            else {
                cur = &exps[ev++];
                if (step < 32) events_in_step[step]++;
                printf(" event %d: %s %s (step %d)\n", ev, kname[cur->k], cur->native ? "native" : "emulation", step);
                check(cur->step == step, "happens in step %d (expected %d)", step, cur->step);
                check(vpb_run == 2 && vpb_a[0] == cur->vec && vpb_a[1] == (uint32_t)cur->vec + 1u,
                      "vector reads: %d cycles with VPB, %06x %06x (expected 2: %04x %04x)", vpb_run, vpb_a[0],
                      vpb_run > 1 ? vpb_a[1] : 0, cur->vec, cur->vec + 1);
                int np = cur->native ? 4 : 3;
                bool pok = (int)writes.size() == np;
                for (size_t i = 1; pok && i < writes.size(); i++) pok = writes[i].first == writes[0].first - i;
                if (pok && !cur->native) pok = (writes[0].first & 0xFFFF00) == 0x000100;
                if (pok && cur->native) pok = (writes[0].first >> 16) == 0;
                check(pok, "%d pushes at consecutive descending stack addresses (got %zu, first %06x)", np, writes.size(),
                      writes.empty() ? 0 : writes[0].first);
                if (pok) {
                    uint32_t pbr = cur->native ? writes[0].second : 0;
                    int o = cur->native ? 1 : 0;
                    ret = pbr << 16 | writes[o].second << 8 | writes[o + 1].second;
                    pushed_p = writes[o + 2].second;
                    uint32_t want = (cur->k == IRQ || cur->k == NMI) ? last_fetch : (last_fetch & 0xFF0000) | ((last_fetch + 2) & 0xFFFF);
                    check(ret == want, "return address pushed %06x (expected %06x)", ret, want);
                    if (!cur->native && cur->k != COP)
                        check(((pushed_p >> 4) & 1) == (cur->k == BRK), "pushed B = %d (expected %d)", (pushed_p >> 4) & 1, cur->k == BRK);
                    if (cur->k == IRQ && cur->step == 1) check(pushed_p & 0x08, "pushed P has D = 1 (set before the IRQ)");
                }
                st = HANDLER;
            }
            vpb_run = 0;
        }
        if (fetch) {
            if (st == HANDLER && !vpb) {
                uint16_t P = cpu->DBG_P;
                check(((P >> 2) & 1) == 1 && ((P >> 3) & 1) == 0, "handler entry: I = %d D = %d (expected 1 0)", (P >> 2) & 1, (P >> 3) & 1);
                check(cpu->DBG_PBR == 0, "handler entry: PBR = %02x (expected 00)", cpu->DBG_PBR);
                check(((P >> 8) & 1) == !cur->native, "handler entry: E = %d", (P >> 8) & 1);
                st = AFTER_RTI;                    // the handler's RTI completes the event
            } else if (st == AFTER_RTI && last_fetch_op == 0x40) {
                uint16_t P = cpu->DBG_P;
                uint8_t want_p = cur->native ? pushed_p : (pushed_p | 0x30);
                check(a == ret, "RTI returns to %06x (expected %06x)", a, ret);
                check((P & 0xFF) == want_p, "RTI restores P = %02x (expected %02x)", P & 0xFF, want_p);
                st = IDLE;
            }
            last_fetch = a; last_fetch_op = din;
            writes.clear();
        }
        // interrupt lines for the next cycle
        if (irq_delay > 0 && --irq_delay == 0) { irq_low = true; irq_delay = -1; }
        cpu->IRQ_N = !irq_low;
        cpu->NMI_N = !(nmi_hold || nmi_low > 0);
        if (nmi_low > 0) nmi_low--;
        cpu->CLK = 1; cpu->eval();
    }
    check(done, "program reached its end (%ld cycles)", cyc);
    check(ev == nexp, "%d of %d interrupt entries seen", ev, nexp);
    check(step_vpb[6] == 0, "step 6 (WAI with I = 1): no vector pull (%d VPB cycles)", step_vpb[6]);
    check(events_in_step[8] == 1, "step 8 (NMI held low): exactly one NMI (%d)", events_in_step[8]);
    check(mem[0x3010] == 0xAB, "TCD $3000 + STA $10 wrote $00:3010 (%02x)", mem[0x3010]);
    check(mem[0x5FFF] == 0xC3, "TCS $5FFF + PHA wrote $00:5FFF (%02x)", mem[0x5FFF]);
    check(mem[0x4005] == 0x77, "PEA $4000 + PLD + STA $05 wrote $00:4005 (%02x)", mem[0x4005]);
    printf("%s: %d failed checks\n", fails ? "S2 FAIL" : "S2 PASS", fails);
    cpu->final(); delete cpu;
    return fails ? 1 : 0;
}

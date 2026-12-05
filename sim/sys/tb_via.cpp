// tb_via.cpp - cycle test of the VIA 6522 timer 1 (x16-k325t, milestone 2).
// The VIA is clocked as in x16_sys: one 8 MHz cycle = two clk16 edges, 'rising' on the first (into PHI2
// high), 'falling' on the second (end of the cycle, where reads and writes act).
// Test 1: free-running T1 (ACR = $40), IER = $C0, latch L written via T1CL / T1CH, every IRQ cleared one
// cycle later by reading T1CL (as an interrupt handler would).  Measures the cycle distance between
// successive IRQ assertions.  W65C22 / 6522: the free-run interrupt period is L + 2 cycles (the
// emulator's via.c uses the same: "cnt + reload + 2").  L = 40000 and 38461 are the latches 2RX16
// computes for its 50 Hz and 52 Hz music tick at 8 MHz (main.s setup_via_timer: 8e6 / Hz / 4).
// Test 2: one-shot (ACR = $00): cycles from the T1CH write to the IRQ.
// Prints PASS / FAIL; exit code 1 on failure.
#include "Viecdrv_via6522.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <vector>

static Viecdrv_via6522 *v;
static long cyc = 0;
static int last_irq = 0;
static std::vector<long> irq_at;

static void cycle(int addr, int wen, int ren, int data) {
    // first half: edge into PHI2 high
    v->addr = addr; v->wen = wen; v->ren = ren; v->data_in = data;
    v->rising = 1; v->falling = 0;
    v->clock = 0; v->eval(); v->clock = 1; v->eval();
    // second half: end of the cycle
    v->rising = 0; v->falling = 1;
    v->clock = 0; v->eval(); v->clock = 1; v->eval();
    cyc++;
    if (v->irq && !last_irq) irq_at.push_back(cyc);
    last_irq = v->irq;
}
static void wr(int a, int d) { cycle(a, 1, 0, d); }
static void idle() { cycle(0, 0, 0, 0); }

static int freerun(unsigned L, int n) {
    irq_at.clear();
    wr(0xE, 0x7F); wr(0xB, 0x40); wr(0xD, 0x7F); last_irq = 0; irq_at.clear();
    wr(0xE, 0xC0); wr(0x4, L & 0xFF);
    long w = cyc; wr(0x5, L >> 8);
    long start = cyc;
    while ((int)irq_at.size() < n + 1 && cyc - start < (long)(L + 10) * (n + 2)) {
        bool clear = last_irq;          // IRQ seen at the end of the previous cycle: read T1CL now
        cycle(clear ? 0x4 : 0x0, 0, clear ? 1 : 0, 0);
    }
    int bad = 0;
    printf("free-run L=%u: T1CH write at cycle %ld, first IRQ after %ld cycles; periods:", L, w + 1, irq_at.empty() ? -1 : irq_at[0] - (w + 1));
    for (size_t i = 1; i < irq_at.size(); i++) {
        long p = irq_at[i] - irq_at[i - 1];
        printf(" %ld", p);
        if (p != (long)L + 2) bad++;
    }
    printf("  (expect %u) %s\n", L + 2, (bad || irq_at.size() < (size_t)n + 1) ? "FAIL" : "PASS");
    wr(0xE, 0x7F); wr(0xB, 0x00); cycle(0x4, 0, 1, 0);
    return bad || irq_at.size() < (size_t)n + 1;
}

static long oneshot(unsigned L) {
    irq_at.clear();
    wr(0xE, 0x7F); wr(0xB, 0x00); wr(0xD, 0x7F); last_irq = 0; irq_at.clear();
    wr(0xE, 0xC0); wr(0x4, L & 0xFF);
    wr(0x5, L >> 8);
    long w = cyc;
    for (unsigned k = 0; k < L + 20 && irq_at.empty(); k++) idle();
    long d = irq_at.empty() ? -1 : irq_at[0] - w;
    printf("one-shot L=%u: IRQ at the end of cycle %ld after the T1CH write cycle (6522: N + 1.5 cycles from the write's PHI2)\n", L, d);
    cycle(0x4, 0, 1, 0);
    return d;
}

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    v = new Viecdrv_via6522;
    v->reset = 1; v->port_a_i = 0xFF; v->port_b_i = 0xFF; v->ca1_i = 1; v->ca2_i = 1; v->cb1_i = 1; v->cb2_i = 1;
    for (int i = 0; i < 4; i++) idle();
    v->reset = 0; idle();
    int fail = 0;
    fail |= freerun(40000, 6);
    fail |= freerun(38461, 6);
    fail |= freerun(2, 8);
    fail |= freerun(0, 8);
    long d1 = oneshot(100), d2 = oneshot(1000);
    if (d1 < 0 || d2 - d1 != 900) { printf("one-shot FAIL (difference %ld, expect 900)\n", d2 - d1); fail = 1; }
    printf("%s\n", fail ? "VIA TIMER TEST FAIL" : "VIA TIMER TEST PASS");
    delete v;
    return fail;
}

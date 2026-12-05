// tb_cpu.cpp: Verilator main for 65C02 candidates; same protocol as tb_cpu.vhd.
// One bench_cycle() call per CPU cycle while clk is low (after the falling edge), outputs applied
// at once, sampled by the core at the next rising edge.
#include "Vdut_wrap.h"
#include "verilated.h"
#include <cstdio>
extern "C" int bench_cycle(int addr, int flags);
int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    Vdut_wrap *d = new Vdut_wrap;
    d->clk = 1; d->res_n = 0; d->irq_n = 1; d->nmi_n = 1; d->rdy = 1; d->rdata = 0;
    d->eval();
    long nchg = 0;
    for (;;) {
        d->clk = 0; d->eval();
        int a = d->addr, w = d->we;
        int fl = (w & 1) | ((d->sync & 1) << 1) | ((d->wdata & 0xff) << 8) | ((d->noread & 1) << 16);
        int r = bench_cycle(a, fl);
        d->rdata = r & 0xff;
        d->res_n = (r >> 8) & 1; d->irq_n = (r >> 9) & 1; d->nmi_n = (r >> 10) & 1; d->rdy = (r >> 11) & 1;
        d->eval();
        if (d->addr != a || d->we != w) {
            if (++nchg <= 5) fprintf(stderr, "BUS-CHANGED after read data was applied\n");
        }
        if (r & 0x1000) break;
        d->clk = 1; d->eval();
    }
    if (nchg) fprintf(stderr, "bus changes: %ld\n", nchg);
    d->final(); delete d;
    return 0;
}

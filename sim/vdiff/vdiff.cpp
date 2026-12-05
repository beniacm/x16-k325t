// vdiff.cpp -- differential simulation: upstream VERA v48.0.1 (reference, iCE40 primitives
// modelled by yosys' simulation models) against our vendor-neutral port, both driven by the
// same 8 MHz 65C02-style bus master, compared on every 25 MHz clock.
//
// Time base: 1 unit = 0.5 ns.  clk25: period 80 units (rising edge at t % 80 == 0).
// CPU: 8 MHz, cycle = 250 units, cycle k starts at PHASE + 250 k.  Within a cycle:
//   +10  address, chip select, R/W valid        (cs low only for cycles that access VERA)
//   +125 PHI2 high: rd_n or wr_n low, write data driven
//   +248 the CPU samples read data (compared between the models)
//   +249 PHI2 low: strobes released (data still held)
//   +252 bus idle again (address/data/cs change)
// PHASE is chosen so no CPU edge coincides with a clock edge (CPU and VERA clocks come from
// one MMCM on the K325T; the real X16 has unrelated crystals).
//
// Compared every clk25 rising edge (after the edge): vga_r/g/b, hsync, vsync, irq_n, spi_sck,
// spi_mosi, spi_ssel_n, audio lrck/bck/data, data-bus output enable and (when enabled) the
// data-bus output.  Compared at every CPU read: the byte the CPU latches.
// Each model has its own SPI slave (same deterministic responder), so a divergence in the SPI
// master shows up on the pins.

#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>
#include <functional>
#include <set>
#include "verilated.h"
#include "Vref.h"
#include "Vport.h"

double sc_time_stamp() { return 0; }
static int g_argc; static char **g_argv;   // +verilator+... options for every context

// ---------------------------------------------------------------------------------------------
// Bus script
enum OpKind { OP_W, OP_R, OP_IDLE, OP_UNTIL, OP_PPM };
struct Op { OpKind k; uint8_t a; uint8_t v; uint32_t n; std::string name; };

struct Script {
    std::string name;
    std::vector<Op> ops;
    uint64_t end_cycle = 0;   // run at least until this CPU cycle
    int gap = 3;              // idle CPU cycles after every access (sta abs = 4 cycles)
    uint8_t dcsel = 0, addrsel = 0;
    uint32_t rng = 1;

    uint32_t rnd() { rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5; return rng; }
    uint8_t rb() { return rnd() & 0xff; }
    void W(uint8_t a, uint8_t v, int g = -1) { ops.push_back({OP_W, a, v, (uint32_t)(g < 0 ? gap : g), ""}); }
    void R(uint8_t a, int g = -1) { ops.push_back({OP_R, a, 0, (uint32_t)(g < 0 ? gap : g), ""}); }
    void idle(uint32_t n) { ops.push_back({OP_IDLE, 0, 0, n, ""}); }
    void until(uint64_t c) { ops.push_back({OP_UNTIL, 0, 0, (uint32_t)c, ""}); }
    void ppm(const std::string &n) { ops.push_back({OP_PPM, 0, 0, 0, n}); }
    // 800 clocks per line = 256 CPU cycles; 525 lines per frame
    static uint64_t line_cycle(uint64_t frame, uint64_t line) { return (frame * 525 + line) * 256; }

    void ctrl(uint8_t dc, uint8_t sel) { dcsel = dc; addrsel = sel; W(0x05, (dc << 1) | sel); }
    void dc(uint8_t d) { ctrl(d, addrsel); }
    // ADDRx_H: incr(7:4) decr(3) nibble-incr(2) nibble-addr(1) addr16(0)
    void addr(uint8_t sel, uint32_t a, uint8_t incr, uint8_t decr = 0, uint8_t nibinc = 0, uint8_t nib = 0) {
        if (sel != addrsel) ctrl(dcsel, sel);
        W(0x00, a & 0xff); W(0x01, (a >> 8) & 0xff);
        W(0x02, (incr << 4) | (decr << 3) | (nibinc << 2) | (nib << 1) | ((a >> 16) & 1));
    }
    void poke(uint32_t a, const std::vector<uint8_t> &d) { addr(0, a, 1); for (auto v : d) W(0x03, v); }
    void poke_rnd(uint32_t a, uint32_t n, int g = 1) { addr(0, a, 1); for (uint32_t i = 0; i < n; i++) W(0x03, rb(), g); }
    void poke_fill(uint32_t a, uint32_t n, uint8_t v, int g = 1) { addr(0, a, 1); for (uint32_t i = 0; i < n; i++) W(0x03, v, g); }
};

// ---------------------------------------------------------------------------------------------
// Model adapters
struct Pins {
    uint8_t r, g, b, hs, vs, irq, sck, mosi, ss, lrck, bck, ad, doe, dout;
    bool operator!=(const Pins &o) const {
        return r != o.r || g != o.g || b != o.b || hs != o.hs || vs != o.vs || irq != o.irq ||
               sck != o.sck || mosi != o.mosi || ss != o.ss || lrck != o.lrck || bck != o.bck ||
               ad != o.ad || doe != o.doe || (doe && dout != o.dout);
    }
};

struct SpiSlave {
    uint8_t miso = 1, rx = 0, tx = 0xA5, psck = 0;
    int ibit = 0, obit = 0;
    uint64_t bytes = 0;
    void step(uint8_t sck, uint8_t mosi, uint8_t ss) {
        if (ss) { ibit = 0; obit = 0; psck = sck; miso = (tx >> 7) & 1; return; }
        if (sck && !psck) {
            rx = (rx << 1) | (mosi & 1);
            if (++ibit == 8) { ibit = 0; bytes++; tx = (uint8_t)(rx * 7 + 0x3D + bytes); }
        } else if (!sck && psck) {
            obit = (obit + 1) & 7;
        }
        psck = sck;
        miso = (tx >> (7 - obit)) & 1;
    }
};

// ref: asynchronous strobes (cs_n, rd_n, wr_n);  port: CPU request (pcs, pwe) + 16 MHz clock
struct BusIn { uint8_t cs_n = 1, rd_n = 1, wr_n = 1, a = 0, d = 0, pcs = 0, pwe = 0, clk16 = 0; };

struct RefDut {
    Vref *m;
    SpiSlave spi;
    explicit RefDut(VerilatedContext *c) { m = new Vref(c, "ref"); }
    void apply(const BusIn &b, uint8_t clk) {
        m->clk25 = clk; m->extbus_cs_n = b.cs_n; m->extbus_rd_n = b.rd_n; m->extbus_wr_n = b.wr_n;
        m->extbus_a = b.a; m->extbus_d = b.d; m->spi_miso = spi.miso;
        m->eval();
        spi.step(m->spi_sck, m->spi_mosi, m->spi_ssel_n_sd);
    }
    Pins pins() const {
        return {m->vga_r, m->vga_g, m->vga_b, m->vga_hsync, m->vga_vsync, m->extbus_irq_n, m->spi_sck,
                m->spi_mosi, m->spi_ssel_n_sd, m->audio_lrck, m->audio_bck, m->audio_data,
                (uint8_t)(m->extbus_d__en ? 1 : 0), m->extbus_d__out};
    }
};

struct PortDut {
    Vport *m;
    SpiSlave spi;
    explicit PortDut(VerilatedContext *c) { m = new Vport(c, "port"); }
    void apply(const BusIn &b, uint8_t clk) {
        m->clk25 = clk; m->clk16 = b.clk16; m->cs = b.pcs; m->we = b.pwe;
        m->a = b.a; m->d = b.d; m->spi_miso = spi.miso;
        m->eval();
        spi.step(m->spi_sck, m->spi_mosi, m->spi_ssel_n_sd);
    }
    Pins pins() const {
        return {m->vga_r, m->vga_g, m->vga_b, m->vga_hsync, m->vga_vsync, m->extbus_irq_n, m->spi_sck,
                m->spi_mosi, m->spi_ssel_n_sd, m->audio_lrck, m->audio_bck, m->audio_data,
                m->bus_read, m->rddata};
    }
};

// ---------------------------------------------------------------------------------------------
struct Stats {
    uint64_t clocks = 0, irq_low = 0, irq_edges = 0, sck_edges = 0, audio_toggles = 0, reads = 0, writes = 0;
    uint64_t nonblack = 0, mismatches = 0;
    std::set<uint16_t> colours;
    std::set<uint8_t> read_values;
    uint8_t pirq = 1, psck = 0, pad = 0;
};

static void print_pins(const char *tag, const Pins &p) {
    printf("    %s rgb=%x%x%x hs=%d vs=%d irq=%d sck=%d mosi=%d ss=%d lrck=%d bck=%d ad=%d oe=%d d=%02x\n", tag,
           p.r, p.g, p.b, p.hs, p.vs, p.irq, p.sck, p.mosi, p.ss, p.lrck, p.bck, p.ad, p.doe, p.dout);
}

static int run_script(Script &s, int phase, const char *outdir, int max_report) {
    VerilatedContext ctx;
    ctx.commandArgs(g_argc, (const char **)g_argv);
    RefDut ref(&ctx);
    PortDut port(&ctx);
    Stats st;
    BusIn bus;
    uint8_t ref_read = 0;
    uint64_t trace_from = getenv("VDIFF_TRACE") ? strtoull(getenv("VDIFF_TRACE"), nullptr, 0) : 0;

    const uint64_t CLK = 80, CYC = 250;
    size_t pc = 0;
    uint64_t cyc = 0;               // current CPU cycle
    uint64_t idle_left = 0;
    bool access = false, is_read = false;
    uint8_t acc_a = 0, acc_v = 0;
    uint64_t t = 0;
    uint8_t clk = 0;
    // ppm capture
    std::string ppm_name; std::vector<uint8_t> img; uint64_t ppm_left = 0;

    // VERA holds itself in reset for ~130 clocks after configuration (por_cnt_r): start the
    // script after 64 CPU cycles (8 us), as a CPU would only after its own reset.
    s.ops.insert(s.ops.begin(), Op{OP_IDLE, 0, 0, 64, ""});

    auto both = [&](void) { ref.apply(bus, clk); port.apply(bus, clk); };
    both();

    // event loop over CPU cycles; inside a cycle, interleave the clock edges
    for (;;) {
        // ---- decide what this CPU cycle does
        access = false;
        if (idle_left) {
            idle_left--;
        } else {
            while (pc < s.ops.size()) {
                Op &o = s.ops[pc];
                if (o.k == OP_UNTIL) { if (cyc < o.n) break; pc++; continue; }
                if (o.k == OP_PPM) { ppm_name = o.name; img.assign(800 * 525 * 3, 0); ppm_left = 800 * 525; pc++; continue; }
                if (o.k == OP_IDLE) { idle_left = o.n ? o.n - 1 : 0; pc++; if (o.n) break; continue; }
                access = true; is_read = (o.k == OP_R); acc_a = o.a; acc_v = o.v; idle_left = o.n; pc++;
                if (trace_from && cyc >= trace_from && cyc <= trace_from + (getenv("VDIFF_TRACE_N") ? atoi(getenv("VDIFF_TRACE_N")) : 60))
                    printf("    trace cyc %llu %s reg %02x val %02x gap %u\n", (unsigned long long)cyc,
                           is_read ? "R" : "W", acc_a, acc_v, o.n);
                break;
            }
        }
        if (pc >= s.ops.size() && !access && idle_left == 0 && cyc >= s.end_cycle) break;

        uint64_t base = phase + cyc * CYC;
        // port's 16 MHz clock: rises at +124 (into PHI2 high) and +249 (end of the cycle),
        // falls at +61 and +186
        const uint64_t ev_off[8] = {10, 61, 124, 125, 186, 248, 249, 252};
        for (int e = 0; e < 8; e++) {
            uint64_t te = base + ev_off[e];
            // clock edges before te
            for (;;) {
                uint64_t next_clk = (t / (CLK / 2) + 1) * (CLK / 2);
                if (next_clk >= te) break;
                t = next_clk;
                clk = (t % CLK) == 0 ? 1 : 0;
                both();
                if (clk) {
                    Pins a = ref.pins(), b = port.pins();
                    st.clocks++;
                    if (a != b) {
                        if (st.mismatches < (uint64_t)max_report) {
                            printf("  MISMATCH at clk %llu (cpu cycle %llu, t=%.1f ns)\n",
                                   (unsigned long long)st.clocks, (unsigned long long)cyc, t / 2.0);
                            print_pins("ref ", a); print_pins("port", b);
                        }
                        st.mismatches++;
                    }
                    if (!a.irq) st.irq_low++;
                    if (a.irq != st.pirq && !a.irq) st.irq_edges++;
                    st.pirq = a.irq;
                    if (a.sck != st.psck) st.sck_edges++;
                    st.psck = a.sck;
                    if (a.ad != st.pad) st.audio_toggles++;
                    st.pad = a.ad;
                    uint16_t col = (a.r << 8) | (a.g << 4) | a.b;
                    st.colours.insert(col);
                    if (col) st.nonblack++;
                    if (ppm_left) {
                        size_t i = (800 * 525 - ppm_left) * 3;
                        img[i] = a.r * 17; img[i + 1] = a.g * 17; img[i + 2] = a.b * 17;
                        if (--ppm_left == 0 && outdir) {
                            std::string fn = std::string(outdir) + "/" + s.name + "_" + ppm_name + ".ppm";
                            FILE *f = fopen(fn.c_str(), "wb");
                            if (f) { fprintf(f, "P6 800 525 255\n"); fwrite(img.data(), 1, img.size(), f); fclose(f); }
                        }
                    }
                }
            }
            t = te;
            if (e == 1 || e == 4) { bus.clk16 = 0; both(); continue; }
            if (e == 2 || e == 6) { bus.clk16 = 1; if (!access) { both(); continue; } }
            if (!access) continue;
            switch (e) {
            case 0: bus.cs_n = 0; bus.a = acc_a; bus.rd_n = 1; bus.wr_n = 1;
                    bus.pcs = 1; bus.pwe = is_read ? 0 : 1; if (!is_read) bus.d = acc_v; break;
            case 2: break;                                   // port: clock edge only
            case 3: if (is_read) bus.rd_n = 0; else { bus.wr_n = 0; bus.d = acc_v; } break;
            case 5:
                if (is_read) {
                    Pins a = ref.pins(), b = port.pins();
                    st.reads++;
                    ref_read = a.dout;
                    st.read_values.insert(a.dout);
                    if (a.dout != b.dout || a.doe != b.doe) {
                        if (st.mismatches < (uint64_t)max_report)
                            printf("  READ MISMATCH cpu cycle %llu reg %02x: ref %02x (oe %d) port %02x (oe %d)\n",
                                   (unsigned long long)cyc, acc_a, a.dout, a.doe, b.dout, b.doe);
                        st.mismatches++;
                    }
                } else st.writes++;
                continue;   // no input change at the sample point
            case 6: bus.rd_n = 1; bus.wr_n = 1; break;    // with the port's clock edge
            case 7:
                // the value the CPU actually uses: vera_cpu_port's sample taken at the +249 edge
                if (is_read && port.m->rddata_q != ref_read) {
                    if (st.mismatches < (uint64_t)max_report)
                        printf("  SAMPLED READ MISMATCH cpu cycle %llu reg %02x: ref %02x port rddata_q %02x\n",
                               (unsigned long long)cyc, acc_a, ref_read, port.m->rddata_q);
                    st.mismatches++;
                }
                bus.cs_n = 1; bus.a = 0; bus.d = 0; bus.pcs = 0; bus.pwe = 0; break;
            }
            both();
        }
        cyc++;
    }
    printf("%-14s phase %d: %llu clocks (%.2f frames), %llu writes, %llu reads (%zu distinct values), "
           "%zu colours, %llu non-black px, irq low %llu clk / %llu edges, spi sck edges %llu / slave bytes %llu, "
           "audio data toggles %llu -> %s (%llu mismatching clocks)\n",
           s.name.c_str(), phase, (unsigned long long)st.clocks, st.clocks / 420000.0,
           (unsigned long long)st.writes, (unsigned long long)st.reads, st.read_values.size(), st.colours.size(),
           (unsigned long long)st.nonblack, (unsigned long long)st.irq_low, (unsigned long long)st.irq_edges,
           (unsigned long long)st.sck_edges, (unsigned long long)ref.spi.bytes, (unsigned long long)st.audio_toggles,
           st.mismatches ? "FAIL" : "PASS", (unsigned long long)st.mismatches);
    fflush(stdout);
#ifdef VDIFF_COVERAGE
    if (outdir) ctx.coveragep()->write((std::string(outdir) + "/cov_" + s.name + ".dat").c_str());
#endif
    delete ref.m; delete port.m;
    return st.mismatches ? 1 : 0;
}

// ---------------------------------------------------------------------------------------------
#include "scripts.inc"

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    g_argc = argc; g_argv = argv;
    std::vector<Script> all = make_scripts();
    const char *outdir = getenv("VDIFF_OUT");
    int phase = getenv("VDIFF_PHASE") ? atoi(getenv("VDIFF_PHASE")) : 3;
    int maxrep = getenv("VDIFF_MAXREP") ? atoi(getenv("VDIFF_MAXREP")) : 5;
    int fails = 0, runs = 0;
    for (auto &s : all) {
        bool sel = true, named = false;
        for (int i = 1; i < argc; i++) if (argv[i][0] != '+') { if (!named) sel = false; named = true; if (s.name == argv[i]) sel = true; }
        if (!sel) continue;
        runs++;
        fails += run_script(s, phase, outdir, maxrep);
    }
    printf("VDIFF %s: %d of %d scripts mismatched\n", fails ? "FAIL" : "PASS", fails, runs);
    return fails ? 1 : 0;
}

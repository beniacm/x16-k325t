// tb_sst816.cpp: SingleStepTests/65816 v1 bench for P65C816 (GHDL netlist, Verilator).
// usage: Vp65c816_sst [-v N] [-c] file.bin ...   (files from tools/sst816_convert.py)
//   -v N  print the first N failing cases per file in detail;  -c  CSV-ish one line per file only
//
// Bus protocol of P65C816 (read in P65C816.vhd): every register, the microcode word (MCode) and IR load at
// the rising CLK edge when EN = RDY_IN and CE (and not WAI/STP).  A_OUT, WE (active low), VDA, VPA, VPB,
// MLB and D_OUT are combinational from those registers, so they are valid for the whole cycle before the
// edge that ends it; D_IN is sampled at that edge (IR, DR, T, P, PC ...).  Here CE = 1 on every clock:
// one clock = one bus cycle.  Memory is asynchronous: D_IN = mem[A_OUT] before the edge; a write
// (WE = 0) is stored at the edge.
//
// State set-up without touching the core: after reset the bench feeds a preamble program (served by
// position, not by address: opcode fetches = VDA & VPA start the next preamble instruction, further
// VDA- or VPA-reads take its next bytes, writes are discarded) that sets D, DBR, S, X, Y, A, E, P and
// finally JMLs to PBR:PC.  The next opcode fetch is cycle 0 of the test, served from the case's RAM.
// The run stops before the first opcode fetch at cycle index >= the reference cycle count; the
// registers are read there through the debug ports added by dbgports.patch (simulation only).
//
// Pass criteria (fixed 2026-12-09 before the first comparison run, see doc/cpu816-qualification.md):
//   PRIMARY (a case passes only if all hold):
//     final A X Y S D DBR PBR PC P E equal; every final RAM byte equal; cycle count equal;
//     per cycle: VDA, VPA and read/write equal on every cycle; address and data equal on every cycle
//     where the reference has VDA or VPA active (data only where the reference value is not null).
//   SECONDARY (counted and reported, not part of pass/fail):
//     address on cycles where the reference has VDA = VPA = 0 ("io-addr"); VPB; MLB; the E/M/X
//     status columns (compared with the core's P(8)/P(5)/P(4) during the cycle).
#include "Vp65c816_sst.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <string>
#include <vector>
#include <unordered_map>
#include <map>

struct State { uint16_t pc, s; uint8_t p; uint16_t a, x, y; uint8_t dbr; uint16_t d; uint8_t pbr, e; };
struct Cyc { uint32_t addr; uint8_t fl; uint16_t data; };
struct Case { State ini, fin; std::vector<uint32_t> iram, fram; std::vector<Cyc> cyc; };

static const uint8_t *rd_p;
static uint8_t rd8() { return *rd_p++; }
static uint16_t rd16() { uint16_t v = rd_p[0] | (rd_p[1] << 8); rd_p += 2; return v; }
static uint32_t rd32() { uint32_t v = rd_p[0] | (rd_p[1] << 8) | (rd_p[2] << 16) | ((uint32_t)rd_p[3] << 24); rd_p += 4; return v; }
static State rdstate() {
    State s; s.pc = rd16(); s.s = rd16(); s.p = rd8(); s.a = rd16(); s.x = rd16(); s.y = rd16();
    s.dbr = rd8(); s.d = rd16(); s.pbr = rd8(); s.e = rd8(); return s;
}

static Vp65c816_sst *cpu;
static std::unordered_map<uint32_t, uint8_t> mem;

static void tick_reset() {
    cpu->RST_N = 0; cpu->CLK = 0; cpu->eval(); cpu->CLK = 1; cpu->eval();
    cpu->CLK = 0; cpu->eval(); cpu->CLK = 1; cpu->eval();
    cpu->RST_N = 1; cpu->CLK = 0; cpu->eval();
}

struct Rec { uint32_t addr; bool we, vda, vpa, vpb, mlb; uint8_t data; uint8_t emx; };

// one bus cycle: returns the record of the cycle; clocks its end edge unless stop_before is set and
// the cycle is an opcode fetch
enum Phase { PH_RESET, PH_PRE, PH_TEST };

static std::vector<std::vector<uint8_t>> pre;
static int pre_idx, pre_pos;
static Phase ph;
static bool pre_err;
static int seen_vpb;

static void build_preamble(const State &s) {
    pre.clear();
    auto I = [&](std::initializer_list<int> b) { std::vector<uint8_t> v; for (int x : b) v.push_back((uint8_t)x); pre.push_back(v); };
    uint16_t s1 = s.e ? (uint16_t)(0x0100 | ((s.s - 1) & 0xFF)) : (uint16_t)(s.s - 1);
    I({0x18}); I({0xFB});                                  // CLC XCE: native
    I({0xC2, 0x30});                                       // REP #$30
    I({0xA9, s.d & 0xFF, s.d >> 8}); I({0x5B});            // LDA #D, TCD
    I({0xE2, 0x20}); I({0xA9, s.dbr}); I({0x48}); I({0xAB, s.dbr}); I({0xC2, 0x20});   // DBR via PHA/PLB
    I({0xA9, s1 & 0xFF, s1 >> 8}); I({0x1B});              // LDA #S-1, TCS
    I({0xA2, s.x & 0xFF, s.x >> 8}); I({0xA0, s.y & 0xFF, s.y >> 8}); I({0xA9, s.a & 0xFF, s.a >> 8});
    if (s.e) { I({0x38}); I({0xFB}); }                     // SEC XCE: emulation
    I({0x28, s.p});                                        // PLP
    I({0x5C, s.pc & 0xFF, s.pc >> 8, s.pbr});              // JML long
}

static Rec cycle(bool *stopped, bool stop_at_fetch) {
    Rec r;
    cpu->CLK = 0; cpu->eval();
    r.addr = cpu->A_OUT & 0xFFFFFF; r.we = !cpu->WE; r.vda = cpu->VDA; r.vpa = cpu->VPA;
    r.vpb = !cpu->VPB; r.mlb = !cpu->MLB;
    r.emx = ((cpu->DBG_P >> 8) & 1) << 2 | ((cpu->DBG_P >> 5) & 1) << 1 | ((cpu->DBG_P >> 4) & 1);
    bool fetch = r.vda && r.vpa && !r.we;
    uint8_t din = 0;
    *stopped = false;
    if (ph == PH_RESET) {
        if (r.vpb) { seen_vpb = 1; din = (r.addr & 1) ? 0x80 : 0x00; }
        else if (seen_vpb && fetch) { ph = PH_PRE; pre_idx = -1; }
    }
    if (ph == PH_PRE) {
        if (fetch) {
            pre_idx++; pre_pos = 0;
            if (pre_idx == (int)pre.size()) ph = PH_TEST;
        }
        if (ph == PH_PRE && !r.we) {
            if (fetch || r.vda || r.vpa) {
                if (pre_pos < (int)pre[pre_idx].size()) din = pre[pre_idx][pre_pos++];
                else { pre_err = true; din = 0; }
            }
        }
    }
    if (ph == PH_TEST) {
        if (stop_at_fetch && fetch) { *stopped = true; r.data = 0; return r; }
        if (!r.we) { auto it = mem.find(r.addr); din = it == mem.end() ? 0 : it->second; }
    }
    cpu->D_IN = din; cpu->eval();
    r.data = r.we ? (uint8_t)cpu->D_OUT : din;
    uint32_t a2 = cpu->A_OUT & 0xFFFFFF;
    if (a2 != r.addr) fprintf(stderr, "bus changed after D_IN\n");
    if (ph == PH_TEST && r.we) mem[r.addr] = r.data;
    cpu->CLK = 1; cpu->eval();
    return r;
}

static const char *reg_names[] = {"A", "X", "Y", "S", "D", "DBR", "PBR", "PC", "P", "E"};

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    int verbose = 0; bool csv = false;
    std::vector<std::string> files;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "-v") && i + 1 < argc) verbose = atoi(argv[++i]);
        else if (!strcmp(argv[i], "-c")) csv = true;
        else if (argv[i][0] != '+') files.push_back(argv[i]);
    }
    cpu = new Vp65c816_sst;
    cpu->CE = 1; cpu->RDY_IN = 1; cpu->NMI_N = 1; cpu->IRQ_N = 1; cpu->ABORT_N = 1; cpu->D_IN = 0;
    long tot_cases = 0, tot_pass = 0;
    for (auto &fn : files) {
        FILE *f = fopen(fn.c_str(), "rb");
        if (!f) { fprintf(stderr, "cannot open %s\n", fn.c_str()); return 2; }
        std::vector<uint8_t> buf; { fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET); buf.resize(n); if (fread(buf.data(), 1, n, f) != (size_t)n) return 2; fclose(f); }
        rd_p = buf.data();
        if (memcmp(rd_p, "S816", 4)) { fprintf(stderr, "bad file %s\n", fn.c_str()); return 2; }
        rd_p += 4; rd8(); int op = rd8(); int emu = rd8(); rd8(); uint32_t n = rd32();
        std::map<std::string, long> prim, sec;
        long pass = 0, shown = 0;
        for (uint32_t ci = 0; ci < n; ci++) {
            Case c; c.ini = rdstate(); c.fin = rdstate();
            int k = rd16(); for (int i = 0; i < k; i++) c.iram.push_back(rd32());
            k = rd16(); for (int i = 0; i < k; i++) c.fram.push_back(rd32());
            k = rd16(); for (int i = 0; i < k; i++) { Cyc y; uint32_t w = rd32(); y.addr = w & 0xFFFFFF; y.fl = w >> 24; y.data = rd16(); c.cyc.push_back(y); }
            // run
            mem.clear();
            for (uint32_t w : c.iram) mem[w & 0xFFFFFF] = w >> 24;
            build_preamble(c.ini); pre_err = false; seen_vpb = 0; ph = PH_RESET;
            tick_reset();
            std::vector<Rec> recs; bool stopped = false; int guard = 0;
            // reset + preamble
            while (ph != PH_TEST && guard < 400) {
                Rec r = cycle(&stopped, false); guard++;
                if (ph == PH_TEST) recs.push_back(r);     // this was the test's cycle 0 (its opcode fetch)
            }
            bool timeout = false;
            if (ph != PH_TEST) timeout = true;
            int ncyc = (int)c.cyc.size();
            while (!timeout) {
                bool stop_ok = (int)recs.size() >= ncyc;
                Rec r = cycle(&stopped, stop_ok);
                if (stopped) break;
                recs.push_back(r);
                if ((int)recs.size() > ncyc + 64) { timeout = true; break; }
            }
            std::vector<std::string> pf, sf;
            if (pre_err) pf.push_back("preamble");
            if (timeout) pf.push_back("timeout");
            // final registers
            State g;
            g.a = cpu->DBG_A; g.x = cpu->DBG_X; g.y = cpu->DBG_Y; g.s = cpu->DBG_S; g.d = cpu->DBG_D;
            g.dbr = cpu->DBG_DBR; g.pbr = cpu->DBG_PBR; g.pc = cpu->DBG_PC; g.p = cpu->DBG_P & 0xFF; g.e = (cpu->DBG_P >> 8) & 1;
            uint32_t gv[10] = {g.a, g.x, g.y, g.s, g.d, g.dbr, g.pbr, g.pc, g.p, g.e};
            uint32_t fv[10] = {c.fin.a, c.fin.x, c.fin.y, c.fin.s, c.fin.d, c.fin.dbr, c.fin.pbr, c.fin.pc, c.fin.p, c.fin.e};
            std::string regbad;
            if (!timeout) for (int i = 0; i < 10; i++) if (gv[i] != fv[i]) { regbad += regbad.empty() ? "" : ","; regbad += reg_names[i]; }
            if (!regbad.empty()) pf.push_back("reg:" + regbad);
            bool rambad = false;
            for (uint32_t w : c.fram) { auto it = mem.find(w & 0xFFFFFF); uint8_t v = it == mem.end() ? 0 : it->second; if (v != (w >> 24)) rambad = true; }
            if (rambad) pf.push_back("ram");
            if (!timeout && (int)recs.size() != ncyc) pf.push_back("cycles");
            bool busbad = false, ioaddr = false, vpbbad = false, mlbbad = false, emxbad = false;
            int nc = std::min((int)recs.size(), ncyc);
            for (int i = 0; i < nc; i++) {
                const Cyc &y = c.cyc[i]; const Rec &r = recs[i];
                bool rv = y.fl & 1, rp = y.fl & 2, rvp = y.fl & 4, rread = y.fl & 8, rl = y.fl & 128;
                uint8_t remx = ((y.fl >> 4) & 1) << 2 | ((y.fl >> 5) & 1) << 1 | ((y.fl >> 6) & 1);
                if (r.vda != rv || r.vpa != rp || r.we == rread) busbad = true;
                if (rv || rp) {
                    if (r.addr != y.addr) busbad = true;
                    if (y.data != 0x100 && r.data != y.data) busbad = true;
                } else if (r.addr != y.addr) ioaddr = true;
                if (r.vpb != rvp) vpbbad = true;
                if (r.mlb != rl) mlbbad = true;
                if (r.emx != remx) emxbad = true;
            }
            if (busbad) pf.push_back("bus");
            if (ioaddr) sf.push_back("io-addr");
            if (vpbbad) sf.push_back("vpb");
            if (mlbbad) sf.push_back("mlb");
            if (emxbad) sf.push_back("emx");
            for (auto &s : pf) prim[s]++;
            for (auto &s : sf) sec[s]++;
            if (pf.empty()) pass++;
            else if (shown < verbose) {
                shown++;
                printf("  FAIL case %u:", ci); for (auto &s : pf) printf(" %s", s.c_str()); printf("\n");
                printf("    init  A=%04x X=%04x Y=%04x S=%04x D=%04x DBR=%02x PBR=%02x PC=%04x P=%02x E=%d\n",
                       c.ini.a, c.ini.x, c.ini.y, c.ini.s, c.ini.d, c.ini.dbr, c.ini.pbr, c.ini.pc, c.ini.p, c.ini.e);
                printf("    want  A=%04x X=%04x Y=%04x S=%04x D=%04x DBR=%02x PBR=%02x PC=%04x P=%02x E=%d\n",
                       c.fin.a, c.fin.x, c.fin.y, c.fin.s, c.fin.d, c.fin.dbr, c.fin.pbr, c.fin.pc, c.fin.p, c.fin.e);
                printf("    got   A=%04x X=%04x Y=%04x S=%04x D=%04x DBR=%02x PBR=%02x PC=%04x P=%02x E=%d\n",
                       g.a, g.x, g.y, g.s, g.d, g.dbr, g.pbr, g.pc, g.p, g.e);
                int m = std::max((int)recs.size(), ncyc);
                for (int i = 0; i < m && i < 40; i++) {
                    char a[64] = "", b[64] = "";
                    if (i < ncyc) { const Cyc &y = c.cyc[i]; snprintf(a, sizeof a, "%06x %s %c%c%c%c", y.addr, y.data == 0x100 ? "--" : (std::string(1, "0123456789abcdef"[y.data >> 4]) + "0123456789abcdef"[y.data & 15]).c_str(), y.fl & 1 ? 'd' : '-', y.fl & 2 ? 'p' : '-', y.fl & 4 ? 'v' : '-', y.fl & 8 ? 'r' : 'w'); }
                    if (i < (int)recs.size()) { const Rec &r = recs[i]; snprintf(b, sizeof b, "%06x %02x %c%c%c%c", r.addr, r.data, r.vda ? 'd' : '-', r.vpa ? 'p' : '-', r.vpb ? 'v' : '-', r.we ? 'w' : 'r'); }
                    printf("    %2d ref %-22s core %s\n", i, a, b);
                }
            }
        }
        tot_cases += n; tot_pass += pass;
        printf("%02x %c %4u pass %4ld fail %4ld", op, emu ? 'e' : 'n', n, pass, (long)n - pass);
        for (auto &kv : prim) printf(" %s=%ld", kv.first.c_str(), kv.second);
        printf(" |");
        for (auto &kv : sec) printf(" %s=%ld", kv.first.c_str(), kv.second);
        printf("\n");
        fflush(stdout);
    }
    if (!csv) fprintf(stderr, "total cases %ld pass %ld fail %ld\n", tot_cases, tot_pass, tot_cases - tot_pass);
    cpu->final(); delete cpu;
    return 0;
}

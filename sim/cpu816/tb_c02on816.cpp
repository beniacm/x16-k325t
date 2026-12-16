// tb_c02on816.cpp: criteria row S3 -- the SingleStepTests wdc65c02 v1 vectors (65C02 format of
// sim/cpu/tools/sst2bin.py) run on P65C816 in EMULATION mode.  Compared: final A (low byte), X, Y, S (low
// byte; high byte must be $01), P (bits 7, 6, 3..0; bits 5 / 4 are M / X = 1 on the 816 in emulation mode),
// PC, and every final RAM byte.  Memory is 64 KB: the bank byte of the 816's address is ignored, as on the
// X16 board (indexed addresses past $FFFF wrap into bank 0 there, as on the 65C02).  Cycle count and bus are not judged (reported: cycles differ).
// The CPU state is set by the same preamble as tb_sst816.cpp (no core internals written).
// usage: Vp65c816_c02 file.bin ...   (file name = opcode hex) ; one line per opcode:
//   <op> <cases> pass <n> fail <n> [bcd_invalid_fail=<n>] [reg:...=n] [ram=n] | cycles_differ=<n>
#include "Vp65c816_c02.h"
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
struct Rec { uint32_t addr; bool we, vda, vpa, vpb, mlb; uint8_t data; uint8_t emx; };
enum Phase { PH_RESET, PH_PRE, PH_TEST };
static std::vector<std::vector<uint8_t>> pre;
static int pre_idx, pre_pos;
static Phase ph;
static bool pre_err;
static int seen_vpb;
static Vp65c816_c02 *cpu;
static std::unordered_map<uint32_t, uint8_t> mem;

static void tick_reset() {
    cpu->RST_N = 0; cpu->CLK = 0; cpu->eval(); cpu->CLK = 1; cpu->eval();
    cpu->CLK = 0; cpu->eval(); cpu->CLK = 1; cpu->eval();
    cpu->RST_N = 1; cpu->CLK = 0; cpu->eval();
}


// one bus cycle: returns the record of the cycle; clocks its end edge unless stop_before is set and
// the cycle is an opcode fetch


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
        if (!r.we) { auto it = mem.find(r.addr & 0xFFFF); /* bank byte ignored, as the X16 board */ din = it == mem.end() ? 0 : it->second; }
    }
    cpu->D_IN = din; cpu->eval();
    r.data = r.we ? (uint8_t)cpu->D_OUT : din;
    uint32_t a2 = cpu->A_OUT & 0xFFFFFF;
    if (a2 != r.addr) fprintf(stderr, "bus changed after D_IN\n");
    if (ph == PH_TEST && r.we) mem[r.addr & 0xFFFF] = r.data;
    cpu->CLK = 1; cpu->eval();
    return r;
}


static const uint8_t *rp;
static uint8_t g8() { return *rp++; }
static uint16_t g16() { uint16_t v = rp[0] | rp[1] << 8; rp += 2; return v; }
struct CState { uint16_t pc; uint8_t s, a, x, y, p; std::vector<std::pair<uint16_t, uint8_t>> ram; };
static CState gstate() { CState s; s.pc = g16(); s.s = g8(); s.a = g8(); s.x = g8(); s.y = g8(); s.p = g8();
    int n = g16(); for (int i = 0; i < n; i++) { uint16_t a = g16(); uint8_t v = g8(); s.ram.push_back({a, v}); } return s; }
static bool is_adcsbc(int op) { int lo = op & 0x1F; int hi = op >> 5; return (hi == 3 || hi == 7) && (lo == 0x01 || lo == 0x05 || lo == 0x09 || lo == 0x0D || lo == 0x11 || lo == 0x12 || lo == 0x15 || lo == 0x19 || lo == 0x1D); }
static bool bad_bcd(uint8_t v) { return (v & 0x0F) > 9 || (v >> 4) > 9; }

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    cpu = new Vp65c816_c02;
    cpu->CE = 1; cpu->RDY_IN = 1; cpu->NMI_N = 1; cpu->IRQ_N = 1; cpu->ABORT_N = 1; cpu->D_IN = 0;
    for (int fi = 1; fi < argc; fi++) {
        if (argv[fi][0] == '+') continue;
        std::string fn = argv[fi];
        int op = strtol(fn.substr(fn.size() - 6, 2).c_str(), 0, 16);
        FILE *f = fopen(fn.c_str(), "rb"); if (!f) { fprintf(stderr, "cannot open %s\n", fn.c_str()); return 2; }
        std::vector<uint8_t> buf; fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET); buf.resize(n);
        if (fread(buf.data(), 1, n, f) != (size_t)n) return 2; fclose(f);
        rp = buf.data(); uint32_t cnt = rp[0] | rp[1] << 8 | rp[2] << 16 | (uint32_t)rp[3] << 24; rp += 4;
        std::map<std::string, long> prim; long pass = 0, bcdinv = 0, cycdiff = 0;
        for (uint32_t ci = 0; ci < cnt; ci++) {
            CState in = gstate(), out = gstate();
            int nc = g8(); std::vector<std::pair<uint16_t, uint8_t>> rd; std::vector<int> kinds;
            for (int i = 0; i < nc; i++) { uint16_t a = g16(); uint8_t v = g8(); uint8_t k = g8(); rd.push_back({a, v}); kinds.push_back(k); }
            mem.clear();
            for (auto &w : in.ram) mem[w.first] = w.second;
            State s{}; s.pc = in.pc; s.s = 0x0100 | in.s; s.p = in.p | 0x30; s.a = in.a; s.x = in.x; s.y = in.y; s.e = 1;
            build_preamble(s); pre_err = false; seen_vpb = 0; ph = PH_RESET;
            tick_reset();
            bool stopped = false; int guard = 0, cycles = 0;
            while (ph != PH_TEST && guard < 400) { cycle(&stopped, false); guard++; if (ph == PH_TEST) cycles = 1; }
            bool timeout = ph != PH_TEST;
            while (!timeout) {
                cycle(&stopped, true);
                if (stopped) break;
                if (++cycles > 64) timeout = true;
            }
            std::string bad;
            if (pre_err) bad += "preamble,";
            if (timeout) bad += "timeout,";
            if ((cpu->DBG_A & 0xFF) != out.a) bad += "A,";
            if (cpu->DBG_X != out.x) bad += "X,";
            if (cpu->DBG_Y != out.y) bad += "Y,";
            if (cpu->DBG_S != (0x0100 | out.s)) bad += "S,";
            if ((cpu->DBG_P & 0xCF) != (out.p & 0xCF)) bad += "P,";
            if (cpu->DBG_PC != out.pc || cpu->DBG_PBR != 0) bad += "PC,";
            if (!((cpu->DBG_P >> 8) & 1)) bad += "E,";
            bool rambad = false;
            for (auto &w : out.ram) { auto it = mem.find(w.first); uint8_t v = it == mem.end() ? 0 : it->second; if (v != w.second) rambad = true; }
            if (rambad) bad += "ram,";
            if (cycles != nc) cycdiff++;
            if (bad.empty()) { pass++; continue; }
            bad.pop_back();
            bool inv = false;
            if (is_adcsbc(op) && (in.p & 0x08)) {
                // operand = the last read before any decimal extra cycle (the 65C02 adds one cycle in decimal mode)
                int oi = nc - 2; uint8_t operand = oi >= 0 ? rd[oi].second : 0;
                inv = bad_bcd(in.a) || bad_bcd(operand);
            }
            if (inv) { bcdinv++; continue; }
            prim[bad]++;
        }
        long fails = (long)cnt - pass;
        printf("%02x %5u pass %5ld fail %5ld", op, cnt, pass, fails);
        if (bcdinv) printf(" bcd_invalid_fail=%ld", bcdinv);
        for (auto &kv : prim) printf(" reg:%s=%ld", kv.first.c_str(), kv.second);
        printf(" | cycles_differ=%ld\n", cycdiff);
        fflush(stdout);
    }
    cpu->final(); delete cpu;
    return 0;
}

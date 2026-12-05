/*
 * bench.c - core-independent bus responder for qualifying 65C02 cores.
 *
 * The HDL side (GHDL wrapper via VHPIDIRECT, or a Verilator C++ main) calls
 * bench_cycle() exactly once per CPU bus cycle, at a moment where the core's
 * outputs for that cycle are stable.  The return value carries the read data
 * the core must see for this cycle and the control pin levels for this cycle
 * (the core samples them at the clock edge that ends the cycle, which models
 * the W65C02S sampling its inputs during PHI2 of the cycle).
 *
 *   int bench_cycle(int addr, int flags)
 *     flags bit 0      : 1 = write cycle
 *     flags bit 1      : SYNC (opcode fetch)
 *     flags bits 15..8 : write data
 *     flags bit 16     : 1 = the core does NOT strobe a read in this cycle
 *                        (only some cores tell; counted, otherwise the cycle is
 *                        treated as a read of addr, as on the real chip)
 *   return bits 7..0   : read data
 *          bit 8       : RESB   (1 = run)
 *          bit 9       : IRQB   (1 = idle)
 *          bit 10      : NMIB   (1 = idle)
 *          bit 11      : RDY    (1 = run)
 *          bit 12      : done   (the wrapper stops the simulation)
 *
 * Modes (environment variable BENCH_MODE):
 *   sst  SingleStepTests 65x02 (converted by sst2bin.py).  Per test: the bench
 *        injects a preamble (LDX #s-1, TXS, LDA #a, LDX #x, LDY #y, PLP, JMP pc)
 *        served from an overlay, runs the instruction under test against the
 *        test memory until the next SYNC, then injects a postamble (PHP,
 *        STA $0200, STX $0201, STY $0202) whose bus writes reveal S, P, A, X,
 *        Y; the address of the first postamble fetch is the final PC.  No core
 *        internals are read.  Three separate verdicts per test: final state
 *        (registers + listed RAM), cycle count, bus trace (address, direction
 *        and write data of every cycle that both sides have).
 *        BENCH_VEC (dir), BENCH_OPS ("all" or "a9,b1,..."), BENCH_N (cases per
 *        opcode, default all), BENCH_OUT (report file), BENCH_EX (examples
 *        printed per opcode and verdict, default 2).
 *   prog Run a 64 KB binary (Klaus Dormann's tests): BENCH_BIN, BENCH_START,
 *        BENCH_SUCCESS (hex), BENCH_MAXCYC.  Stops at the first instruction
 *        that branches/jumps to itself (the tests' trap) and reports it.
 *   dir  Directed tests, see directed.c (BENCH_OUT).
 *
 * Written for the x16-k325t project, 2026-12-04.  MIT licence (as the project).
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#define R_RES  0x100
#define R_IRQ  0x200
#define R_NMI  0x400
#define R_RDY  0x800
#define R_DONE 0x1000
#define IDLE_CTRL (R_RES | R_IRQ | R_NMI | R_RDY)

static int initialised = 0;
static int mode = 0;            /* 0 sst, 1 prog, 2 dir */
static FILE *out;
static long long total_cycles = 0;
static long long trace_n = 0;

int directed_cycle(int addr, int flags);   /* directed.c */
void directed_init(FILE *o);

/* ------------------------------------------------------------------ SST */

typedef struct { uint16_t pc; uint8_t s, a, x, y, p; int nram; uint16_t *ra; uint8_t *rv; } state_t;
typedef struct { state_t ini, fin; int ncyc; uint16_t ca[64]; uint8_t cv[64], ck[64]; } test_t;

static uint8_t *vbuf; static size_t vlen, vpos;
static int ops[256], nops, opi;          /* opcode list and index */
static int ncases, casei, maxcases, op_loaded;
static test_t T;

static uint8_t mem[65536];
static uint32_t gen[65536], curgen = 1;

/* injection */
/* An injected sequence is laid out as one contiguous program at the address of its first opcode fetch,
   so every read of those addresses returns the program byte whatever the cycle (prefetches and dummy
   reads of the next opcode see what real memory would hold).  A read of the instruction's data address
   (PLP's pull) returns its data value; any other read returns the data value too. */
typedef struct { uint8_t b[3]; int len; uint8_t data; int daddr; } inj_t;
static inj_t q[8]; static int qn, qi;    /* queue */
static inj_t *cur_inj; static uint16_t inj_pc;
static uint8_t prog_b[32]; static int prog_len; static uint16_t prog_base;

enum { PH_RESET, PH_RESWAIT, PH_PRE, PH_TEST, PH_POST };
static int phase, phase_cyc, reset_cnt;

/* captured */
static int tcyc;                 /* cycles of the test instruction so far */
static uint16_t tr_a[80]; static uint8_t tr_v[80], tr_k[80];
static int fin_pc, fin_s, fin_p, fin_a, fin_x, fin_y, got_mask;
static int timeout_flag, pre_fail;
static int noread_cycles;

/* per-opcode statistics */
static int st_foreign, st_writes;
static int st_state, st_cyc, st_trace, st_any, st_tmo, st_pre, ex_state, ex_cyc, ex_trace, maxex;
static int glob_pass_ops, glob_ops;
static long long glob_cases, glob_fail_cases;

static int envint(const char *n, int d) { const char *v = getenv(n); return v ? (int)strtol(v, 0, 0) : d; }

static uint16_t rd16(void) { uint16_t v = vbuf[vpos] | (vbuf[vpos + 1] << 8); vpos += 2; return v; }
static uint8_t rd8(void) { return vbuf[vpos++]; }

static void read_state(state_t *s)
{
    s->pc = rd16(); s->s = rd8(); s->a = rd8(); s->x = rd8(); s->y = rd8(); s->p = rd8();
    s->nram = rd16();
    s->ra = realloc(s->ra, sizeof(uint16_t) * (s->nram + 1));
    s->rv = realloc(s->rv, s->nram + 1);
    for (int i = 0; i < s->nram; i++) { s->ra[i] = rd16(); s->rv[i] = rd8(); }
}

static int load_opfile(int op)
{
    char fn[512];
    const char *dir = getenv("BENCH_VEC");
    snprintf(fn, sizeof fn, "%s/%02x.bin", dir ? dir : ".", op);
    FILE *f = fopen(fn, "rb");
    if (!f) return 0;
    fseek(f, 0, SEEK_END); vlen = ftell(f); fseek(f, 0, SEEK_SET);
    free(vbuf); vbuf = malloc(vlen);
    if (fread(vbuf, 1, vlen, f) != vlen) { fclose(f); return 0; }
    fclose(f);
    vpos = 0;
    ncases = vbuf[0] | (vbuf[1] << 8) | (vbuf[2] << 16) | (vbuf[3] << 24); vpos = 4;
    if (maxcases > 0 && ncases > maxcases) ncases = maxcases;
    casei = 0;
    st_state = st_cyc = st_trace = st_any = st_tmo = st_pre = st_foreign = st_writes = 0; ex_state = ex_cyc = ex_trace = 0;
    return 1;
}

static void read_test(void)
{
    read_state(&T.ini); read_state(&T.fin);
    T.ncyc = rd8();
    for (int i = 0; i < T.ncyc; i++) { T.ca[i] = rd16(); T.cv[i] = rd8(); T.ck[i] = rd8(); }
    curgen++;
    for (int i = 0; i < T.ini.nram; i++) { mem[T.ini.ra[i]] = T.ini.rv[i]; gen[T.ini.ra[i]] = curgen; }
}

static uint8_t memrd(uint16_t a) { return gen[a] == curgen ? mem[a] : 0x00; }

static void qpush(uint8_t b0, uint8_t b1, uint8_t b2, int len, uint8_t data)
{
    q[qn].b[0] = b0; q[qn].b[1] = b1; q[qn].b[2] = b2; q[qn].len = len; q[qn].data = data; q[qn].daddr = -1; qn++;
}

/* called at the SYNC that starts a sequence: lay the program out at addr */
static void start_seq(uint16_t addr)
{
    prog_len = 0; prog_base = addr;
    for (int i = 0; i < qn; i++) for (int k = 0; k < q[i].len; k++) prog_b[prog_len++] = q[i].b[k];
    qi = 0;
}

static void queue_preamble(void)
{
    qn = qi = 0;
    qpush(0xA2, (uint8_t)(T.ini.s - 1), 0, 2, 0);   /* LDX #s-1 */
    qpush(0x9A, 0, 0, 1, 0);                        /* TXS      */
    qpush(0xA9, T.ini.a, 0, 2, 0);                  /* LDA #a   */
    qpush(0xA2, T.ini.x, 0, 2, 0);                  /* LDX #x   */
    qpush(0xA0, T.ini.y, 0, 2, 0);                  /* LDY #y   */
    qpush(0x28, 0, 0, 1, T.ini.p);                  /* PLP (stack read served as p) */
    q[qn - 1].daddr = 0x100 | T.ini.s;
    qpush(0x4C, T.ini.pc & 0xff, T.ini.pc >> 8, 3, 0); /* JMP pc */
}

static void queue_postamble(void)
{
    qn = qi = 0;
    qpush(0x08, 0, 0, 1, 0xEE);                     /* PHP        */
    qpush(0x8D, 0x00, 0x02, 3, 0xEE);               /* STA $0200  */
    qpush(0x8E, 0x01, 0x02, 3, 0xEE);               /* STX $0201  */
    qpush(0x8C, 0x02, 0x02, 3, 0xEE);               /* STY $0202  */
}

static void print_trace(const char *what)
{
    fprintf(out, "    %s  case %d: op %02x pc %04x s %02x a %02x x %02x y %02x p %02x\n", what,
            casei, ops[opi], T.ini.pc, T.ini.s, T.ini.a, T.ini.x, T.ini.y, T.ini.p);
    int n = tcyc > T.ncyc ? tcyc : T.ncyc;
    if (n > 24) n = 24;
    for (int i = 0; i < n; i++) {
        char e[32] = "", g[32] = "";
        if (i < T.ncyc) snprintf(e, sizeof e, "%04x %02x %c", T.ca[i], T.cv[i], T.ck[i] ? 'r' : 'W');
        if (i < tcyc) snprintf(g, sizeof g, "%04x %02x %c", tr_a[i], tr_v[i], tr_k[i] ? 'r' : 'W');
        int bad = !(i < T.ncyc && i < tcyc && T.ca[i] == tr_a[i] && T.ck[i] == tr_k[i] && (T.ck[i] || T.cv[i] == tr_v[i]));
        fprintf(out, "      %2d exp %-10s got %-10s %s\n", i, e, g, bad ? "<--" : "");
    }
    fprintf(out, "      final exp pc %04x s %02x a %02x x %02x y %02x p %02x | got pc %04x s %02x a %02x x %02x y %02x p %02x\n",
            T.fin.pc, T.fin.s, T.fin.a, T.fin.x, T.fin.y, T.fin.p | 0x30,
            fin_pc, fin_s, fin_a, fin_x, fin_y, fin_p);
}

static void evaluate_test(void)
{
    int bad_state = 0, bad_cyc = 0, bad_trace = 0, bad_foreign = 0, bad_writes = 0;
    if (timeout_flag) { bad_state = bad_cyc = bad_trace = 1; st_tmo++; }
    else {
        if (got_mask != 0x1f) bad_state = 1;
        if (fin_pc != T.fin.pc || fin_s != T.fin.s || fin_a != T.fin.a || fin_x != T.fin.x ||
            fin_y != T.fin.y || fin_p != (T.fin.p | 0x30)) bad_state = 1;
        for (int i = 0; i < T.fin.nram; i++)
            if (memrd(T.fin.ra[i]) != T.fin.rv[i]) bad_state = 1;
        if (tcyc != T.ncyc) bad_cyc = 1;
        int n = tcyc < T.ncyc ? tcyc : T.ncyc;
        for (int i = 0; i < n; i++)
            if (T.ca[i] != tr_a[i] || T.ck[i] != tr_k[i] || (!T.ck[i] && T.cv[i] != tr_v[i])) bad_trace = 1;
        /* side-effect view of the trace: a read of an address the real chip does not access at all in this
           instruction ("foreign read": would trigger read-sensitive I/O), and any difference in the
           sequence of writes (address, data, count) */
        int m = tcyc < 80 ? tcyc : 80;
        for (int i = 0; i < m; i++) {
            if (!tr_k[i]) continue;
            int seen = 0;
            for (int k = 0; k < T.ncyc; k++) if (T.ca[k] == tr_a[i]) { seen = 1; break; }
            /* reads of the instruction's own bytes / the next opcode are program memory: not counted */
            if (((tr_a[i] - T.ini.pc) & 0xffff) < 4 || ((tr_a[i] - T.fin.pc) & 0xffff) < 3) seen = 1;
            if (!seen) { bad_foreign = 1; break; }
        }
        int we_e = 0, we_g = 0;
        for (int k = 0; k < T.ncyc; k++) if (!T.ck[k]) we_e++;
        for (int i = 0; i < m; i++) if (!tr_k[i]) we_g++;
        if (we_e != we_g) bad_writes = 1;
        else {
            int k = 0;
            for (int i = 0; i < m; i++) if (!tr_k[i]) {
                while (k < T.ncyc && T.ck[k]) k++;
                if (k >= T.ncyc || T.ca[k] != tr_a[i] || T.cv[k] != tr_v[i]) { bad_writes = 1; break; }
                k++;
            }
        }
    }
    st_foreign += bad_foreign; st_writes += bad_writes;
    if (pre_fail) st_pre++;
    st_state += bad_state; st_cyc += bad_cyc; st_trace += bad_trace;
    if (bad_state || bad_cyc || bad_trace) st_any++;
    glob_cases++;
    if (bad_state || bad_cyc || bad_trace) glob_fail_cases++;
    if (bad_cyc && ex_cyc < maxex) { ex_cyc++; print_trace(timeout_flag ? "CYCLES(timeout)" : "CYCLES"); }
    else if (bad_trace && ex_trace < maxex) { ex_trace++; print_trace("TRACE"); }
    else if (bad_state && ex_state < maxex) { ex_state++; print_trace("STATE"); }
}

static void finish_op(void)
{
    int op = ops[opi];
    fprintf(out, "OP %02x cases %d state_fail %d cycle_fail %d trace_fail %d any_fail %d timeouts %d preamble_fail %d foreign_read %d write_diff %d %s\n",
            op, casei, st_state, st_cyc, st_trace, st_any, st_tmo, st_pre, st_foreign, st_writes, st_any ? "FAIL" : "PASS");
    fflush(out);
    glob_ops++;
    if (!st_any && casei > 0) glob_pass_ops++;
}

/* advance to the next test; returns 0 when everything is done */
static int next_test(void)
{
    while (1) {
        if (opi < 0 || casei >= ncases) {
            if (opi >= 0 && op_loaded) finish_op();
            op_loaded = 0;
            opi++;
            if (opi >= nops) return 0;
            if (!load_opfile(ops[opi])) { fprintf(out, "OP %02x MISSING\n", ops[opi]); ncases = casei = 0; continue; }
            op_loaded = 1;
            if (ncases == 0) continue;
        }
        read_test();
        casei++;
        return 1;
    }
}

static int serve_inject(int addr, int we, int wdata, int sync)
{
    /* returns read data for an injected-instruction cycle */
    (void)wdata;
    if (we) return 0;
    if (cur_inj && cur_inj->daddr == addr && !sync) return cur_inj->data;
    int off = (addr - prog_base) & 0xffff;
    if (off < prog_len) return prog_b[off];
    return cur_inj ? cur_inj->data : 0xEE;
}

static int sst_cycle(int addr, int flags)
{
    int we = flags & 1, sync = (flags >> 1) & 1, wdata = (flags >> 8) & 0xff;
    if (flags & 0x10000) noread_cycles++;
    phase_cyc++;
    switch (phase) {
    case PH_RESET:
        if (++reset_cnt >= 4) { phase = PH_RESWAIT; phase_cyc = 0; }
        return 0x10 | (IDLE_CTRL & ~R_RES);
    case PH_RESWAIT:
        if (sync && addr == 0x1010) {
            /* first opcode fetch at the reset vector target: start the preamble here (a SYNC some cores
               show inside their reset sequence is ignored) */
            queue_preamble(); start_seq(addr);
            phase = PH_PRE; phase_cyc = 0;
            break;   /* fall into injection handling below */
        }
        if (phase_cyc > 200) { fprintf(out, "ABORT: no SYNC within 200 cycles after reset\n"); return R_DONE | IDLE_CTRL; }
        return 0x10 | IDLE_CTRL;   /* vector $1010 */
    default: break;
    }

    if (phase == PH_PRE || phase == PH_POST) {
        if (sync) {
            if (qi < qn) { cur_inj = &q[qi++]; inj_pc = addr; }
            else if (phase == PH_PRE) {
                /* preamble done: this fetch is cycle 0 of the instruction under test */
                pre_fail = (addr != T.ini.pc);
                phase = PH_TEST; tcyc = 0; timeout_flag = 0;
                goto test_cycle;
            } else {
                /* postamble done: evaluate, start the next test's preamble here */
                evaluate_test();
                if (!next_test()) {
                    fprintf(out, "SUMMARY ops %d pass_all_three %d cases %lld failing_cases %lld cycles %lld noread_cycles %d\n",
                            glob_ops, glob_pass_ops, glob_cases, glob_fail_cases, total_cycles, noread_cycles);
                    fclose(out); out = stderr;
                    return R_DONE | IDLE_CTRL;
                }
                queue_preamble(); start_seq(addr);
                phase = PH_PRE;
                cur_inj = &q[qi++]; inj_pc = addr;
            }
        }
        if (phase == PH_POST && we) {
            /* capture postamble writes */
            if (cur_inj->b[0] == 0x08) { fin_s = addr & 0xff; fin_p = wdata; got_mask |= 3; if ((addr >> 8) != 1) got_mask &= ~3; }
            else if (cur_inj->b[0] == 0x8D && addr == 0x0200) { fin_a = wdata; got_mask |= 4; }
            else if (cur_inj->b[0] == 0x8E && addr == 0x0201) { fin_x = wdata; got_mask |= 8; }
            else if (cur_inj->b[0] == 0x8C && addr == 0x0202) { fin_y = wdata; got_mask |= 16; }
        }
        if (phase_cyc > 400) { fprintf(out, "ABORT: injection phase stuck at %04x\n", addr); return R_DONE | IDLE_CTRL; }
        return serve_inject(addr, we, wdata, sync) | IDLE_CTRL;
    }

test_cycle:
    if (phase == PH_TEST) {
        if (sync && tcyc > 0) {
            /* next opcode fetch: instruction under test complete */
            fin_pc = addr; got_mask = 0;
            queue_postamble(); start_seq(addr);
            phase = PH_POST; phase_cyc = 0;
            cur_inj = &q[qi++]; inj_pc = addr;
            return serve_inject(addr, we, wdata, sync) | IDLE_CTRL;
        }
        int rv = 0;
        if (we) { mem[addr] = wdata; gen[addr] = curgen; }
        else rv = memrd(addr);
        if (tcyc < 80) { tr_a[tcyc] = addr; tr_v[tcyc] = we ? wdata : rv; tr_k[tcyc] = !we; }
        tcyc++;
        if (tcyc > 60) {
            /* no SYNC: count as timeout, reset the core and continue with the next test */
            timeout_flag = 1; got_mask = 0;
            evaluate_test();
            if (!next_test()) {
                fprintf(out, "SUMMARY ops %d pass_all_three %d cases %lld failing_cases %lld cycles %lld noread_cycles %d\n",
                        glob_ops, glob_pass_ops, glob_cases, glob_fail_cases, total_cycles, noread_cycles);
                fclose(out); out = stderr;
                return R_DONE | IDLE_CTRL;
            }
            phase = PH_RESET; reset_cnt = 0; phase_cyc = 0;
            return rv | (IDLE_CTRL & ~R_RES);
        }
        return rv | IDLE_CTRL;
    }
    return 0xEE | IDLE_CTRL;
}

static void sst_init(void)
{
    const char *o = getenv("BENCH_OPS");
    maxcases = envint("BENCH_N", 0);
    maxex = envint("BENCH_EX", 2);
    nops = 0;
    if (!o || !strcmp(o, "all")) { for (int i = 0; i < 256; i++) ops[nops++] = i; }
    else {
        char *s = strdup(o), *t = strtok(s, ",");
        while (t && nops < 256) { ops[nops++] = (int)strtol(t, 0, 16); t = strtok(0, ","); }
        free(s);
    }
    opi = -1;
    if (!next_test()) { fprintf(out, "no tests\n"); exit(1); }
    phase = PH_RESET; reset_cnt = 0; phase_cyc = 0;
}

/* ------------------------------------------------------------------ PROG */

static uint8_t pmem[65536];
static int p_state, p_start, p_success, p_last_sync = -1, p_reset_cnt;
static long long p_maxcyc, p_instr;
static inj_t p_jmp;

static int prog_cycle(int addr, int flags)
{
    int we = flags & 1, sync = (flags >> 1) & 1, wdata = (flags >> 8) & 0xff;
    if (p_state == 0) { if (++p_reset_cnt >= 4) p_state = 1; return 0 | (IDLE_CTRL & ~R_RES); }
    if (p_state == 1) {
        if (sync) { p_state = 2; cur_inj = &p_jmp; inj_pc = addr; q[0] = p_jmp; qn = 1; start_seq(addr); qi = 1; }
        else return pmem[addr] | IDLE_CTRL;
    }
    if (p_state == 2) {
        if (sync && cur_inj && addr != inj_pc) { cur_inj = 0; p_state = 3; }
        else return serve_inject(addr, we, wdata, sync) | IDLE_CTRL;
    }
    if (sync) {
        p_instr++;
        if (addr == p_last_sync) {
            fprintf(out, "TRAP at %04x after %lld cycles, %lld instructions: %s (success address %04x)\n",
                    addr, total_cycles, p_instr, addr == p_success ? "PASS" : "FAIL", p_success);
            fprintf(out, "  zp $00-$0f:"); for (int i = 0; i < 16; i++) fprintf(out, " %02x", pmem[i]);
            fprintf(out, "\n  test case byte $0200: %02x\n", pmem[0x200]);
            fclose(out); out = stderr;
            return R_DONE | IDLE_CTRL;
        }
        p_last_sync = addr;
    }
    if (total_cycles > p_maxcyc) {
        fprintf(out, "TIMEOUT after %lld cycles, pc %04x: FAIL\n", total_cycles, addr);
        fclose(out); out = stderr;
        return R_DONE | IDLE_CTRL;
    }
    if (we) { pmem[addr] = wdata; return IDLE_CTRL; }
    return pmem[addr] | IDLE_CTRL;
}

static void prog_init(void)
{
    const char *fn = getenv("BENCH_BIN");
    FILE *f = fn ? fopen(fn, "rb") : 0;
    if (!f) { fprintf(out, "no BENCH_BIN\n"); exit(1); }
    size_t n = fread(pmem, 1, 65536, f); fclose(f);
    p_start = envint("BENCH_START", 0x400);
    p_success = envint("BENCH_SUCCESS", 0);
    p_maxcyc = envint("BENCH_MAXCYC", 200000000);
    p_jmp.b[0] = 0x4C; p_jmp.b[1] = p_start & 0xff; p_jmp.b[2] = p_start >> 8; p_jmp.len = 3; p_jmp.data = 0xEE; p_jmp.daddr = -1;
    fprintf(out, "prog %s (%zu bytes) start %04x success %04x\n", fn, n, p_start, p_success);
}

/* ------------------------------------------------------------------ entry */

int bench_cycle(int addr, int flags)
{
    if (!initialised) {
        initialised = 1;
        const char *o = getenv("BENCH_OUT");
        out = o ? fopen(o, "w") : stdout;
        if (!out) out = stdout;
        trace_n = envint("BENCH_TRACE", 0);
        const char *m = getenv("BENCH_MODE");
        if (m && !strcmp(m, "prog")) { mode = 1; prog_init(); }
        else if (m && !strcmp(m, "dir")) { mode = 2; directed_init(out); }
        else { mode = 0; sst_init(); }
    }
    total_cycles++;
    addr &= 0xffff;
    int r;
    switch (mode) {
    case 1: r = prog_cycle(addr, flags); break;
    case 2: r = directed_cycle(addr, flags); break;
    default: r = sst_cycle(addr, flags); break;
    }
    if (trace_n > 0 && total_cycles <= trace_n)
        fprintf(stderr, "cyc %6lld %04x %c %02x %s ctrl %x\n", total_cycles, addr, (flags & 1) ? 'W' : 'r',
                (flags & 1) ? (flags >> 8) & 0xff : r & 0xff, (flags & 2) ? "SYNC" : "    ", (r >> 8) & 0x1f);
    return r;
}

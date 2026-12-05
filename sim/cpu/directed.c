/*
 * directed.c - directed 65C02 tests (interrupts, reset, WAI, STP, RDY, the X16 ROM's $E2 probe).
 * Linked with bench.c; BENCH_MODE=dir.  Same per-cycle protocol as bench.c: directed_cycle() gets the
 * bus of one cycle and returns read data + pin levels for that cycle (the core samples the pins at the
 * end of the cycle, i.e. a level returned for cycle c models a level present during PHI2 of cycle c).
 *
 * Expected behaviour and where it comes from (cited in the report):
 *  [DS]   W65C02S data sheet (WDC, 2022-04-08): reset sequence 7 cycles, D=0 and I=1 after reset and
 *         interrupts, RDY stops the processor in write cycles too, WAI pulls RDY low until an interrupt,
 *         STP stops until reset, NMIB is edge sensitive.
 *  [NMOS] interrupt polling at the end of the penultimate cycle and the 7-cycle interrupt sequence with
 *         two reads of PC (opcode fetch discarded, then PC again), from the 6502 family documentation
 *         (visual6502 / 64doc); assumed to hold for the W65C02S, the data sheet has no cycle table.
 *  [RES]  reset with RDY low: after RESB and RDY rise the core runs the reset sequence (vector from
 *         FFFC/FFFD, no writes) whatever cycle of whatever instruction the reset interrupted.
 *  [WAI]  WAI with I=1: execution continues with the next instruction without vectoring; with I=0 the
 *         interrupt is taken (W65C02S / W65C816S programming documentation).
 * Written for the x16-k325t project, 2026-12-04.  MIT licence.
 */
#include <stdio.h>
#include <string.h>
#include <stdint.h>

#define R_RES  0x100
#define R_IRQ  0x200
#define R_NMI  0x400
#define R_RDY  0x800
#define R_DONE 0x1000
#define IDLE (R_RES | R_IRQ | R_NMI | R_RDY)

static FILE *o;
static uint8_t m[65536];
typedef struct { uint16_t a; uint8_t d; uint8_t w, s; int ctrl; } cyc_t;
static cyc_t tr[4096];
static int n;                 /* cycles since the start of the test (reset low phase included) */
static int ti;                /* test index */
static int sub;               /* sub-test parameter */
static int t_pass, t_fail;

static void poke(uint16_t a, const uint8_t *b, int len) { memcpy(&m[a], b, len); }
static void vec(uint16_t v, uint16_t target) { m[v] = target & 0xff; m[v + 1] = target >> 8; }

static void result(const char *name, int ok, const char *fmt, ...);
#include <stdarg.h>
static void result(const char *name, int ok, const char *fmt, ...)
{
    va_list ap; va_start(ap, fmt);
    fprintf(o, "%-28s %s  ", name, ok ? "PASS" : "FAIL");
    vfprintf(o, fmt, ap); fprintf(o, "\n"); fflush(o);
    va_end(ap);
    if (ok) t_pass++; else t_fail++;
}

static void dump(int from, int to)
{
    if (from < 0) from = 0;
    if (to > n) to = n;
    for (int i = from; i < to; i++)
        fprintf(o, "      %4d %04x %c %02x %s%s%s%s%s\n", i, tr[i].a, tr[i].w ? 'W' : 'r', tr[i].d, tr[i].s ? "SYNC " : "",
                (tr[i].ctrl & R_RES) ? "" : "RES ", (tr[i].ctrl & R_IRQ) ? "" : "IRQ ", (tr[i].ctrl & R_NMI) ? "" : "NMI ",
                (tr[i].ctrl & R_RDY) ? "" : "RDYlow ");
}

static int find_sync(int from, uint16_t a) { for (int i = from; i < n; i++) if (tr[i].s && tr[i].a == a) return i; return -1; }
static int find_read(int from, uint16_t a) { for (int i = from; i < n; i++) if (!tr[i].w && tr[i].a == a) return i; return -1; }
static int find_write(int from, uint16_t a) { for (int i = from; i < n; i++) if (tr[i].w && tr[i].a == a) return i; return -1; }
static int count_sync(int from, int to) { int c = 0; for (int i = from; i < to && i < n; i++) c += tr[i].s; return c; }

/* ---------------------------------------------------------------- tests */
/* common program: $0200 LDX #$FF / TXS / SED / CLI / loop of NOPs; IRQ handler at $0400 pushes P */
static const uint8_t prog_irq[] = { 0xA2, 0xFF, 0x9A, 0xF8, 0x58,                 /* 0200..0204 */
                                    0xEA, 0xEA, 0xEA, 0xEA, 0xEA, 0xEA, 0xEA, 0xEA,   /* 0205..020C */
                                    0x4C, 0x05, 0x02 };                             /* 020D JMP $0205 */
static const uint8_t handler[] = { 0x08, 0x68, 0x8D, 0x81, 0x02, 0x4C, 0x05, 0x04 }; /* 0400 PHP PLA STA $0281 JMP * */

typedef struct { const char *name; int nsub; void (*setup)(void); int (*hook)(void); void (*check)(void); int maxc; } test_t;

static int mark, mark2;       /* hook state */

/* T0 reset: sequence length, vector, D/I after reset, S after reset */
static void s_reset(void)
{
    static const uint8_t p1[] = { 0xF8, 0x58, 0xA2, 0x80, 0x9A, 0xA9, 0x00, 0x8D, 0xFC, 0xFF, 0xA9, 0x03, 0x8D, 0xFD, 0xFF,
                                  0x4C, 0x0F, 0x02 };   /* SED CLI LDX #$80 TXS; vector := $0300; JMP * ($020F) */
    static const uint8_t p2[] = { 0x08, 0xBA, 0x8E, 0x80, 0x02, 0x4C, 0x05, 0x03 };  /* $0300 PHP TSX STX $0280 JMP * */
    poke(0x0200, p1, sizeof p1); poke(0x0300, p2, sizeof p2); vec(0xFFFC, 0x0200);
}
static int h_reset(void)
{
    if (!mark && tr[n].s && tr[n].a == 0x020F && count_sync(0, n) > 12) mark = n;
    if (mark && n >= mark + 1 && n <= mark + 2) return IDLE & ~R_RES;          /* RESB low for 2 cycles */
    return IDLE;
}
static void c_reset(void)
{
    int rel = mark + 3;                       /* first cycle with RESB high again */
    int f = find_sync(rel, 0x0300);
    int vl = find_read(rel, 0xFFFC), vh = find_read(rel, 0xFFFD);
    int wr = 0; for (int i = rel; i < f && f > 0; i++) wr |= tr[i].w;
    int pw = -1; for (int i = (f > 0 ? f : 0); i < n; i++) if (tr[i].w && (tr[i].a >> 8) == 1) { pw = i; break; }
    int p = pw >= 0 ? tr[pw].d : -1, s_after = pw >= 0 ? (tr[pw].a & 0xff) : -1;
    int seq = f > 0 ? f - rel : -1;
    int ok = f > 0 && vl == f - 2 && vh == f - 1 && !wr && p >= 0 && !(p & 0x08) && (p & 0x04);
    result("reset", ok, "cycles from RESB high to first fetch %d (data sheet: 7-cycle sequence), vector reads %s, writes during sequence %s, "
           "P after reset %02x (D=%d I=%d), S after reset %02x (was 80)",
           seq, (vl == f - 2 && vh == f - 1) ? "last two" : "MISPLACED", wr ? "YES" : "none", p, (p >> 3) & 1, (p >> 2) & 1, s_after);
    dump(mark, f + 1);
}

/* T1 IRQ entry: sequence, pushed P (B=0), D cleared, I set, vector */
static void s_irq(void) { poke(0x0200, prog_irq, sizeof prog_irq); poke(0x0400, handler, sizeof handler); vec(0xFFFC, 0x0200); vec(0xFFFE, 0x0400); }
static int h_irq(void)
{
    if (!mark && tr[n].s && tr[n].a == 0x0208) mark = n;
    if (mark && !mark2 && !tr[n].w && tr[n].a == 0xFFFE) mark2 = n;
    if (mark && (!mark2 || n <= mark2)) return IDLE & ~R_IRQ;
    return IDLE;
}
static void c_irq(void)
{
    /* NOP at $0208 (2 cycles); IRQ low from its fetch -> taken after it.  Expected [NMOS]:
       0209 r (discarded fetch), 0209 r, 01FF W 02, 01FE W 09, 01FD W P(B=0), FFFE r, FFFF r, 0400 SYNC */
    static const struct { uint16_t a; int w; } exp[] = { {0x0209,0},{0x0209,0},{0x01FF,1},{0x01FE,1},{0x01FD,1},{0xFFFE,0},{0xFFFF,0} };
    int st = mark + 2, ok = 1;
    for (int i = 0; i < 7; i++) if (tr[st + i].a != exp[i].a || tr[st + i].w != exp[i].w) ok = 0;
    int f = find_sync(st, 0x0400);
    if (f != st + 7) ok = 0;
    int pc_ok = tr[st + 2].d == 0x02 && tr[st + 3].d == 0x09;
    int ps = tr[st + 4].d;
    int hp = -1; int w = find_write(f > 0 ? f : 0, 0x01FC); if (w >= 0) hp = tr[w].d;
    int okp = pc_ok && !(ps & 0x10) && (ps & 0x20) && (ps & 0x08) && hp >= 0 && !(hp & 0x08) && (hp & 0x04);
    result("irq entry sequence", ok, "7 cycles + fetch at vector target: %s", ok ? "as expected" : "differs (dump below)");
    result("irq stacked P / D / I", okp, "pushed PC %02x%02x, pushed P %02x (B=%d, bit5=%d, D=%d), P in handler %02x (D=%d I=%d)",
           tr[st + 2].d, tr[st + 3].d, ps, (ps >> 4) & 1, (ps >> 5) & 1, (ps >> 3) & 1, hp, (hp >> 3) & 1, (hp >> 2) & 1);
    if (!ok || !okp) dump(mark - 1, (f > 0 ? f : st + 10) + 3);
}

/* T2/T3 IRQ and NMI polling point: LDA abs (4 cycles) at $0208, line asserted from cycle k (0..3) */
static const uint8_t prog_lda[] = { 0xA2, 0xFF, 0x9A, 0xEA, 0x58,
                                    0xAD, 0x00, 0x03, 0xAD, 0x00, 0x03, 0xAD, 0x00, 0x03, 0xAD, 0x00, 0x03,
                                    0x4C, 0x05, 0x02 };
static void s_lat(void) { poke(0x0200, prog_lda, sizeof prog_lda); poke(0x0400, handler, sizeof handler); vec(0xFFFC, 0x0200);
                          vec(0xFFFE, 0x0400); vec(0xFFFA, 0x0400); }
static int h_lat_common(int pin)
{
    if (!mark && tr[n].s && tr[n].a == 0x0208) mark = n;
    if (mark && !mark2 && !tr[n].w && (tr[n].a == 0xFFFE || tr[n].a == 0xFFFA)) mark2 = n;
    if (mark && n >= mark + sub && (!mark2 || n <= mark2)) return IDLE & ~pin;
    return IDLE;
}
static int h_irqlat(void) { return h_lat_common(R_IRQ); }
static int h_nmilat(void) { return h_lat_common(R_NMI); }
static void c_lat_common(const char *what)
{
    int w = find_write(mark, 0x01FE);    /* PCL pushed */
    int wh = find_write(mark, 0x01FF);
    int pc = (w >= 0 && wh >= 0) ? (tr[wh].d << 8 | tr[w].d) : -1;
    /* [NMOS] rule: line low by the penultimate cycle (k <= 2 of 4) -> taken after this LDA (push $020B) */
    int exp = sub <= 2 ? 0x020B : 0x020E;
    char name[64]; snprintf(name, sizeof name, "%s poll, assert at cyc %d", what, sub);
    result(name, pc == exp, "pushed PC %04x, expected %04x (taken after %s)", pc, exp, pc == 0x020B ? "this LDA" : pc == 0x020E ? "next LDA" : "?");
    if (pc != exp) dump(mark - 1, mark + 16);
}
static void c_irqlat(void) { c_lat_common("irq"); }
static void c_nmilat(void) { c_lat_common("nmi"); }

/* T4 NMI edge: held low 60 cycles -> one NMI; handler RTI */
static void s_nmi(void) { static const uint8_t h[] = { 0x40 }; poke(0x0200, prog_irq, sizeof prog_irq); poke(0x0400, h, 1);
                          m[0x0203] = 0xEA; /* no SED */ vec(0xFFFC, 0x0200); vec(0xFFFA, 0x0400); vec(0xFFFE, 0x0500); }
static int h_nmi(void)
{
    if (!mark && tr[n].s && tr[n].a == 0x0208) mark = n;
    if (mark && n >= mark && n < mark + 60) return IDLE & ~R_NMI;
    if (mark && n >= mark + 80 && n < mark + 82) return IDLE & ~R_NMI;     /* second edge */
    return IDLE;
}
static void c_nmi(void)
{
    int c1 = 0, c2 = 0;
    for (int i = mark; i < mark + 80 && i < n; i++) c1 += (!tr[i].w && tr[i].a == 0xFFFA);
    for (int i = mark + 80; i < n; i++) c2 += (!tr[i].w && tr[i].a == 0xFFFA);
    result("nmi edge", c1 == 1 && c2 == 1, "vector reads while held low 60 cycles: %d (expect 1); after a 2-cycle pulse: %d (expect 1)", c1, c2);
}

/* T5/T6 WAI with I=1 (sub 0) and I=0 (sub 1) */
static void s_wai(void)
{
    static const uint8_t p[] = { 0xA2, 0xFF, 0x9A, 0x78, 0xCB, 0xE8, 0x8E, 0x82, 0x02, 0x4C, 0x09, 0x02 };
    poke(0x0200, p, sizeof p); if (sub) m[0x0203] = 0x58;   /* CLI instead of SEI */
    static const uint8_t h[] = { 0x4C, 0x00, 0x04 }; poke(0x0400, h, 3);
    vec(0xFFFC, 0x0200); vec(0xFFFE, 0x0400);
}
static int h_wai(void)
{
    if (!mark && tr[n].s && tr[n].a == 0x0204) mark = n;
    if (mark && n >= mark + 30) { if (!mark2) mark2 = n; return IDLE & ~R_IRQ; }
    return IDLE;
}
static void c_wai(void)
{
    int during = count_sync(mark + 1, mark + 30);
    int f5 = find_sync(mark + 1, 0x0205), fv = find_read(mark + 1, 0xFFFE), f4 = find_sync(mark + 1, 0x0400);
    if (sub == 0) {
        int ok = during == 0 && f5 > mark2 && fv < 0;
        result("wai, I=1", ok, "SYNCs while waiting %d (expect 0); resumed at $0205 %d cycles after IRQ low%s; vectored %s",
               during, f5 >= 0 ? f5 - mark2 : -1, f5 < 0 ? " (never)" : "", fv >= 0 ? "YES" : "no");
        if (!ok) dump(mark, mark + 12);
    } else {
        int w = find_write(mark, 0x01FE);
        int ok = during == 0 && f4 > mark2 && w >= 0 && tr[w].d == 0x05;
        result("wai, I=0", ok, "SYNCs while waiting %d (expect 0); vector fetch at $0400 %d cycles after IRQ low; pushed PCL %02x (expect 05)",
               during, f4 >= 0 ? f4 - mark2 : -1, w >= 0 ? tr[w].d : -1);
        if (!ok) dump(mark, mark + 12);
    }
    fprintf(o, "      WAI bus cycles:\n"); dump(mark, mark + 6);
}

/* T7 STP: no execution after STP, IRQ/NMI do not wake, reset does */
static void s_stp(void)
{
    static const uint8_t p[] = { 0xA2, 0xFF, 0x9A, 0x58, 0xDB, 0xE8, 0x4C, 0x05, 0x02 };
    poke(0x0200, p, sizeof p); static const uint8_t h[] = { 0x40 }; poke(0x0400, h, 1);
    vec(0xFFFC, 0x0200); vec(0xFFFE, 0x0400); vec(0xFFFA, 0x0400);
}
static int h_stp(void)
{
    if (!mark && tr[n].s && tr[n].a == 0x0204) mark = n;
    if (mark && n >= mark + 20 && n < mark + 40) return IDLE & ~R_IRQ;
    if (mark && n >= mark + 45 && n < mark + 47) return IDLE & ~R_NMI;
    if (mark && n >= mark + 70 && n < mark + 72) return IDLE & ~R_RES;
    return IDLE;
}
static void c_stp(void)
{
    int s = count_sync(mark + 1, mark + 70);
    int r = find_sync(mark + 72, 0x0200);
    result("stp", s == 0 && r > 0, "SYNCs after STP incl. IRQ and NMI %d (expect 0); restart after reset %s", s, r > 0 ? "yes" : "NO");
    if (s) dump(mark, mark + 12);
}

/* T8/T9 RDY low 3 cycles in a read cycle (sub 0) and a write cycle (sub 1) */
static void s_rdy(void)
{
    static const uint8_t p[] = { 0xA2, 0xFF, 0x9A, 0xEA, 0xEA, 0xAD, 0x00, 0x03, 0x8D, 0x01, 0x03, 0xE8, 0x4C, 0x0B, 0x02 };
    poke(0x0200, p, sizeof p); m[0x0300] = 0x5A; vec(0xFFFC, 0x0200);
}
static int h_rdy(void)
{
    /* sub 0: the LDA data read; sub 1: the STA write; sub 2: the read cycle just before the STA write (its
       high operand byte): an NMOS-style "RDY ignored when the next cycle writes" core does not stop there */
    uint16_t want = sub == 0 ? 0x0300 : sub == 1 ? 0x0301 : 0x020A;
    if (!mark && n > 4 && tr[n].a == want && tr[n].w == (sub == 1)) mark = n;
    if (mark && n >= mark && n < mark + 3) return IDLE & ~R_RDY;
    return IDLE;
}
static void c_rdy(void)
{
    uint16_t want = sub == 0 ? 0x0300 : sub == 1 ? 0x0301 : 0x020A;
    int rep = 0; for (int i = mark; i < mark + 8 && i < n; i++) rep += (tr[i].a == want);
    int f = find_sync(mark, 0x020B);
    int base = sub == 0 ? 5 : sub == 1 ? 1 : 2;   /* cycles from the held cycle to the INX fetch without RDY */
    int extra = f >= 0 ? f - mark - base : -99;
    int ok = rep == 4 && extra == 3 && m[0x0301] == 0x5A;
    result(sub == 0 ? "rdy in a read cycle" : sub == 1 ? "rdy in a write cycle" : "rdy in the read before a write", ok,
           "address held for %d cycles (expect 4 = 1 + 3 wait), instruction lengthened by %d (expect 3), stored value %02x (expect 5a)",
           rep, extra, m[0x0301]);
    dump(mark - 2, mark + 7);
}

/* T10 the X16 ROM's 65C816 probe: CLC; .byte $E2,$03 must be a 2-byte, 2-cycle NOP; carry stays 0 */
static void s_e2(void)
{
    static const uint8_t p[] = { 0xA2, 0xFF, 0x9A, 0x18, 0xE2, 0x03, 0x08, 0x4C, 0x07, 0x02 };
    poke(0x0200, p, sizeof p); vec(0xFFFC, 0x0200);
}
static int h_e2(void) { if (!mark && tr[n].s && tr[n].a == 0x0204) mark = n; return IDLE; }
static void c_e2(void)
{
    int f = find_sync(mark + 1, 0x0206);
    int w = find_write(mark, 0x01FF);
    int ok = f == mark + 2 && w >= 0 && !(tr[w].d & 1);
    result("$E2 probe (X16 ROM)", ok, "next fetch at $0206 after %d cycles (expect 2), carry after %d (expect 0)",
           f >= 0 ? f - mark : -1, w >= 0 ? tr[w].d & 1 : -1);
    if (!ok) dump(mark - 1, mark + 6);
}

/* T11 BRK with an NMI edge during it [DS table 7-1]: "BRK is executed, and then interrupt is executed"
   (NMOS: the NMI vector is taken and the BRK is lost).  BRK vector -> $0400 RTI, NMI vector -> $0500 RTI. */
static void s_brknmi(void)
{
    static const uint8_t p[] = { 0xA2, 0xFF, 0x9A, 0x58, 0xEA, 0x00, 0x00, 0xEA, 0x4C, 0x07, 0x02 };
    poke(0x0200, p, sizeof p);
    m[0x0400] = 0x40; m[0x0500] = 0x40;
    vec(0xFFFC, 0x0200); vec(0xFFFE, 0x0400); vec(0xFFFA, 0x0500);
}
static int h_brknmi(void)
{
    if (!mark && tr[n].s && tr[n].a == 0x0205) mark = n;       /* BRK fetch */
    if (mark && n >= mark + 1 + sub && n < mark + 3 + sub) return IDLE & ~R_NMI;
    return IDLE;
}
static void c_brknmi(void)
{
    int vb = find_read(mark, 0xFFFE), vn = find_read(mark, 0xFFFA);
    int w = find_write(mark, 0x01FD);
    int ok = vb >= 0 && vn > vb && w >= 0 && (tr[w].d & 0x10);
    char name[64]; snprintf(name, sizeof name, "brk + nmi edge at brk cyc %d", 1 + sub);
    result(name, ok, "BRK vector read at +%d, NMI vector read at +%d (expect BRK first, then NMI), first pushed P %02x (B=%d)",
           vb >= 0 ? vb - mark : -1, vn >= 0 ? vn - mark : -1, w >= 0 ? tr[w].d : -1, w >= 0 ? (tr[w].d >> 4) & 1 : -1);
    if (!ok) dump(mark - 1, mark + 20);
}

/* T12 IRQ while every CPU cycle is stretched by one RDY-low clock (the system's clock-enable pattern):
   loop of 2-byte LDA #imm; the pushed return address must be an instruction boundary (odd: $0205 + 2k).
   Sub-test k asserts IRQ k clocks after the marker. */
static void s_irqrdy(void)
{
    uint8_t p[40]; int n = 0;
    p[n++] = 0xA2; p[n++] = 0xFF; p[n++] = 0x9A; p[n++] = 0x58; p[n++] = 0xEA;      /* 0200..0204 */
    for (int i = 0; i < 12; i++) { p[n++] = 0xA9; p[n++] = 0x00; }                    /* 0205..021C */
    p[n++] = 0x4C; p[n++] = 0x05; p[n++] = 0x02;
    poke(0x0200, p, n); poke(0x0400, handler, sizeof handler); vec(0xFFFC, 0x0200); vec(0xFFFE, 0x0400);
}
static int h_irqrdy(void)
{
    int c = IDLE;
    if (n & 1) c &= ~R_RDY;                         /* every other clock: RDY low (cycle repeats) */
    if (!mark && tr[n].s && tr[n].a == 0x0209) mark = n;
    if (mark && !mark2 && !tr[n].w && tr[n].a == 0xFFFE) mark2 = n;
    if (mark && n >= mark + sub && (!mark2 || n <= mark2)) c &= ~R_IRQ;
    return c;
}
static void c_irqrdy(void)
{
    int w = find_write(mark, 0x01FE), wh = find_write(mark, 0x01FF);
    int pc = (w >= 0 && wh >= 0) ? (tr[wh].d << 8 | tr[w].d) : -1;
    char name[64]; snprintf(name, sizeof name, "irq, RDY every 2nd clk, +%d", sub);
    result(name, pc >= 0x0205 && (pc & 1), "pushed PC %04x (must be an instruction start, odd)", pc);
}

/* T12 reset with RDY low during the reset (as x16_sys holds the CPU clock enable low while it resets the
   machine), injected at every cycle of a loop that covers the instruction classes: immediate, absolute
   read, absolute write, read-modify-write, push, pull, JSR, taken branch, JMP (ind), (zp),Y, JMP abs, RTS.
   RESB and RDY go low together for 3 cycles at cycle 'sub' of the loop's second pass; after both rise the
   core must read FFFC / FFFD, write nothing, and fetch at the vector target ($0280: counts its entries). */
static const uint8_t prog_rr[] = {
    0xA9, 0x11, 0xAD, 0x00, 0x03, 0x8D, 0x01, 0x03, 0xEE, 0x02, 0x03, 0x48, 0x68,   /* 0200 */
    0x20, 0x20, 0x02, 0xD0, 0x00, 0x6C, 0x30, 0x02, 0xB1, 0x40, 0x4C, 0x00, 0x02 };   /* 020D */
static const uint8_t init_rr[] = { 0xA2, 0xFF, 0x9A, 0xEE, 0xF0, 0x02, 0x4C, 0x00, 0x02 };  /* 0280 LDX #$FF TXS INC $02F0 JMP $0200 */
#define RR_LOOP 52
static void s_rstrdy(void)
{
    poke(0x0200, prog_rr, sizeof prog_rr); m[0x0220] = 0x60; vec(0x0230, 0x0215);
    m[0x40] = 0x00; m[0x41] = 0x03; m[0x02F0] = 0; poke(0x0280, init_rr, sizeof init_rr); vec(0xFFFC, 0x0280);
}
static int h_rstrdy(void)
{
    if (!mark && tr[n].s && tr[n].a == 0x0200 && count_sync(0, n) > 15) mark = n;
    if (mark && n >= mark + sub && n < mark + sub + 3) return IDLE & ~R_RES & ~R_RDY;
    return IDLE;
}
static void c_rstrdy(void)
{
    int rel = mark + sub + 3;
    int f = find_sync(rel, 0x0280);
    int vl = find_read(rel, 0xFFFC), vh = find_read(rel, 0xFFFD);
    int wr = 0; for (int i = rel; i < f && f > 0; i++) wr |= tr[i].w;
    int ok = f > 0 && f - rel <= 9 && vl >= 0 && vh == vl + 1 && vh < f && !wr && m[0x02F0] == 2;
    char name[64]; snprintf(name, sizeof name, "reset+RDY low at loop cycle %d", sub);
    result(name, ok, "first fetch at $0280 %d cycles after release, vector reads %s, writes %s, entries %d (expect 2)",
           f > 0 ? f - rel : -1, (vl >= 0 && vh == vl + 1 && vh < f) ? "FFFC/FFFD" : "MISSING", wr ? "YES" : "none", m[0x02F0]);
    if (!ok) dump(mark + sub - 2, f > 0 ? f + 1 : mark + sub + 30);
}

static const test_t tests[] = {
    { "rstrdy", RR_LOOP, s_rstrdy, h_rstrdy, c_rstrdy, 400 },
    { "irqrdy", 8, s_irqrdy, h_irqrdy, c_irqrdy, 300 },
    { "reset", 1, s_reset, h_reset, c_reset, 400 },
    { "irq", 1, s_irq, h_irq, c_irq, 300 },
    { "irqlat", 4, s_lat, h_irqlat, c_irqlat, 300 },
    { "nmilat", 4, s_lat, h_nmilat, c_nmilat, 300 },
    { "nmi", 1, s_nmi, h_nmi, c_nmi, 400 },
    { "wai", 2, s_wai, h_wai, c_wai, 300 },
    { "stp", 1, s_stp, h_stp, c_stp, 300 },
    { "rdy", 3, s_rdy, h_rdy, c_rdy, 300 },
    { "e2", 1, s_e2, h_e2, c_e2, 200 },
    { "brknmi", 4, s_brknmi, h_brknmi, c_brknmi, 300 },
};
#define NT ((int)(sizeof tests / sizeof tests[0]))

static void start_test(void)
{
    memset(m, 0xEA, sizeof m);
    n = 0; mark = mark2 = 0;
    tests[ti].setup();
}

void directed_init(FILE *out) { o = out; ti = 0; sub = 0; start_test(); }

int directed_cycle(int addr, int flags)
{
    int we = flags & 1, sync = (flags >> 1) & 1, wd = (flags >> 8) & 0xff;
    if (n < 4) {                                  /* reset low for 4 cycles at the start of every test */
        if (n < (int)(sizeof tr / sizeof tr[0])) { tr[n].a = addr; tr[n].w = we; tr[n].s = 0; tr[n].d = 0; tr[n].ctrl = IDLE & ~R_RES; }
        n++;
        return IDLE & ~R_RES;
    }
    int rd = 0;
    if (we) m[addr] = wd; else rd = m[addr];
    tr[n].a = addr; tr[n].w = we; tr[n].s = sync; tr[n].d = we ? wd : rd; tr[n].ctrl = IDLE;
    int ctrl = tests[ti].hook();
    tr[n].ctrl = ctrl;
    if (!(ctrl & R_RDY) && we) { /* a held write cycle: the core repeats it; memory sees the same value */ }
    n++;
    if (n >= tests[ti].maxc || n >= (int)(sizeof tr / sizeof tr[0]) - 1) {
        if (!mark) { fprintf(o, "%-28s FAIL  marker never reached (no SYNC at the expected address)\n", tests[ti].name); t_fail++; dump(0, 40); }
        else tests[ti].check();
        if (++sub >= tests[ti].nsub) { sub = 0; ti++; }
        if (ti >= NT) {
            fprintf(o, "DIRECTED pass %d fail %d\n", t_pass, t_fail);
            fflush(o);
            return rd | IDLE | R_DONE;
        }
        start_test();
        return rd | (IDLE & ~R_RES);
    }
    return rd | ctrl;
}

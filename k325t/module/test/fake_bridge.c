/*
 * fake_bridge.c -- an rk_bridge (v4: SD request / answer, write capture, 16-slot read cache,
 * SD_INVAL, core id) plus a scripted "core" behind it, linked into m65io for offline tests:
 *   gcc -include fake_bridge.h m65io.c fake_bridge.c   (fake_bridge.h renames ioctl)
 * Only the spidev ioctls are faked; every other ioctl goes to the kernel.
 *
 * The script (FAKE_SCRIPT=<file>, one step per line, '#' comments) runs on the STATUS polls:
 *   core <id> [<xver>]         reconfiguration: the bridge is away for 0.7 s (MISO high), then
 *                              answers with core id <id>; all bridge state and cache slots cleared;
 *                              core 5: STATUS 64 'X', 65 = xver (default 3: no SD_WNAK)
 *   wait <s>                   nothing for s seconds
 *   read <lba> <expect>        a CMD17 for lba; expect = abs:<n> (sector n of FAKE_CARD), file:<n>
 *                              (sector n of FAKE_X16), err (the out-of-range answer 0x13)
 *   readseq <lba> <count> <abs-of-first>   count consecutive reads (+1 each), each must hold
 *                              abs-of-first + i; then at least one must have come from the cache
 *   write <lba> <sig> <expect> a CMD24 for lba with a block that encodes "W" + lba (sig = 1: 55 AA
 *                              at the end, 0: none); expect = ack, nak (SD_WNAK 0x16) or refused
 *                              (neither in 1.5 s)
 *   inval                      at least one SD_INVAL since the last "core" step (waits <= 3 s)
 *   end
 * Every data block of a test card encodes its absolute sector number (see test_m65io_window.py).
 * Results: one line per step on stderr ("FAKE ok/FAIL ..."), then "FAKE RESULT PASS|FAIL" and exit.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/spi/spidev.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>

static double tnow(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec + t.tv_nsec * 1e-9;
}

/* ---- bridge state */
static int core_id = 1, x16ver = 3;
static double away_until;
static uint8_t flags = 0x08, seq, sdcmds, lastcmd;
static uint32_t lba;
static uint8_t wbuf[512];
static struct { int valid; uint32_t tag; uint8_t d[512]; } slot[16];
static unsigned hits, invals;

/* ---- script */
static char steps[256][128];
static int nsteps, cur = -1, fails, done;
static double step_t;
static int phase;                 /* per step */
static int rd_kind;               /* expectation of the pending read: 0 abs, 1 file, 2 err */
static uint64_t rd_exp;
static uint8_t rd_got[512];
static int rd_state;              /* 0 none, 1 waiting, 2 got data, 3 got error */
static int wr_state;              /* 0 none, 1 pending, 2 acked, 3 refused with SD_WNAK */
static int seq_i, seq_n, seq_hits;
static uint32_t seq_lba;
static uint64_t seq_abs;
static unsigned invals_at_core;

static void res(int ok, const char *fmt, ...)
{
	va_list ap;
	char m[256];
	va_start(ap, fmt);
	vsnprintf(m, sizeof m, fmt, ap);
	va_end(ap);
	fprintf(stderr, "FAKE %s %s\n", ok ? "ok  " : "FAIL", m);
	if (!ok)
		fails++;
}

static void finish(void)
{
	fprintf(stderr, "FAKE RESULT %s (%d failures)\n", fails ? "FAIL" : "PASS", fails);
	fflush(stderr);
	_exit(fails ? 1 : 0);
}

static void load_script(void)
{
	const char *p = getenv("FAKE_SCRIPT");
	FILE *f = p ? fopen(p, "r") : NULL;
	if (!f) {
		fprintf(stderr, "FAKE: no FAKE_SCRIPT\n");
		_exit(2);
	}
	char line[128];
	while (fgets(line, sizeof line, f) && nsteps < 256) {
		char *h = strchr(line, '#');
		if (h)
			*h = 0;
		line[strcspn(line, "\r\n")] = 0;
		if (strspn(line, " \t") == strlen(line))
			continue;
		strcpy(steps[nsteps++], line);
	}
	fclose(f);
}

/* the sector a test card holds at absolute sector n: "SECT" + n (8 bytes) + n-derived fill */
static int block_is(const uint8_t *d, const char *path, uint64_t n)
{
	uint8_t want[512];
	int fd = open(path, O_RDONLY);
	if (fd < 0)
		return 0;
	ssize_t r = pread(fd, want, 512, (off_t)n * 512);
	close(fd);
	return r == 512 && !memcmp(d, want, 512);
}

static void wblock(uint8_t *d, uint32_t l, int sig)
{
	memset(d, 0, 512);
	memcpy(d, "WRIT", 4);
	memcpy(d + 4, &l, 4);
	for (int i = 8; i < 510; i++)
		d[i] = (uint8_t)(l * 7 + i);
	d[510] = sig ? 0x55 : 0x11;
	d[511] = sig ? 0xAA : 0x22;
}

static void issue_read(uint32_t l)
{
	sdcmds++;
	lastcmd = 17;
	lba = l;
	seq++;
	for (int i = 0; i < 16; i++)
		if (slot[i].valid && slot[i].tag == l) {      /* cache hit: answered by the bridge */
			memcpy(rd_got, slot[i].d, 512);
			hits++;
			flags = (flags & ~0x21) | 0x02;
			rd_state = 2;
			return;
		}
	flags = (flags & ~0x22) | 0x01;
	rd_state = 1;
}

static int check_read(void)          /* 1 = finished (result reported by the caller) */
{
	return rd_state >= 2;
}

static int read_ok(void)
{
	const char *card = getenv("FAKE_CARD"), *x16 = getenv("FAKE_X16");
	if (rd_kind == 2)
		return rd_state == 3;
	if (rd_state != 2)
		return 0;
	return block_is(rd_got, rd_kind == 0 ? card : x16, rd_exp);
}

static void next_step(void);

/* advance the script on every STATUS poll */
static void tick(void)
{
	double t = tnow();
	if (done)
		return;
	if (cur < 0) {
		load_script();
		cur = 0;
		phase = 0;
		step_t = t;
	}
	if (t < away_until)
		return;
	if (cur >= nsteps) {
		finish();
	}
	char op[32] = "";
	char a1[48] = "", a2[48] = "", a3[48] = "";
	sscanf(steps[cur], "%31s %47s %47s %47s", op, a1, a2, a3);
	if (t - step_t > 8.0 && strcmp(op, "wait")) {
		res(0, "step '%s' timed out", steps[cur]);
		next_step();
		return;
	}
	if (!strcmp(op, "core")) {
		core_id = atoi(a1);
		x16ver = *a2 ? atoi(a2) : 3;
		away_until = t + 0.7;
		flags = 0x08; seq = 0; sdcmds = 0; lastcmd = 0; lba = 0;
		memset(slot, 0, sizeof slot);
		invals_at_core = invals;
		rd_state = wr_state = 0;
		res(1, "core %d (reconfiguration, X16 interface version %d)", core_id, x16ver);
		next_step();
	} else if (!strcmp(op, "wait")) {
		if (t - step_t >= atof(a1))
			next_step();
	} else if (!strcmp(op, "read")) {
		if (phase == 0) {
			rd_kind = !strncmp(a2, "abs:", 4) ? 0 : !strncmp(a2, "file:", 5) ? 1 : 2;
			rd_exp = rd_kind == 2 ? 0 : strtoull(strchr(a2, ':') + 1, NULL, 0);
			issue_read(strtoul(a1, NULL, 0));
			phase = 1;
		}
		if (check_read()) {
			res(read_ok(), "read %s -> %s (%s)", a1, a2,
			    rd_state == 3 ? "error answer" : "data");
			next_step();
		}
	} else if (!strcmp(op, "readseq")) {
		if (phase == 0) {
			seq_lba = strtoul(a1, NULL, 0);
			seq_n = atoi(a2);
			seq_abs = strtoull(a3, NULL, 0);
			seq_i = 0;
			seq_hits = 0;
			rd_kind = 0;
			phase = 1;
		}
		if (phase == 1) {
			unsigned h0 = hits;
			rd_exp = seq_abs + seq_i;
			issue_read(seq_lba + seq_i);
			if (hits != h0)
				seq_hits++;
			phase = 2;
		}
		if (phase == 2 && check_read()) {
			if (!read_ok()) {
				res(0, "readseq %u+%d: sector %d wrong (%s)", seq_lba, seq_n, seq_i,
				    rd_state == 3 ? "error answer" : "data");
				next_step();
				return;
			}
			if (++seq_i >= seq_n) {
				res(seq_hits > 0, "readseq %u+%d from abs %llu: all right, %d from the cache",
				    seq_lba, seq_n, (unsigned long long)seq_abs, seq_hits);
				next_step();
			} else
				phase = 1;
		}
	} else if (!strcmp(op, "write")) {
		if (phase == 0) {
			uint32_t l = strtoul(a1, NULL, 0);
			/* the command first (decoded, no block yet), the capture on the next poll */
			sdcmds++;
			lastcmd = 24;
			lba = l;
			phase = 1;
		} else if (phase == 1) {
			wblock(wbuf, lba, atoi(a2));
			seq++;
			flags |= 0x04;
			wr_state = 1;
			phase = 2;
			step_t = t;
		} else {
			if (wr_state == 2) {
				res(!strcmp(a3, "ack"), "write %s sig=%s -> acked (want %s)", a1, a2, a3);
				next_step();
			} else if (wr_state == 3) {
				res(!strcmp(a3, "nak"), "write %s sig=%s -> SD_WNAK (want %s)", a1, a2, a3);
				next_step();
			} else if (t - step_t > 1.5) {
				res(!strcmp(a3, "refused"), "write %s sig=%s -> neither ack nor SD_WNAK in 1.5 s "
				    "(want %s)", a1, a2, a3);
				flags &= ~0x04;                    /* the next write starts clean */
				next_step();
			}
		}
	} else if (!strcmp(op, "inval")) {           /* waits up to 3 s (the link check after an outage) */
		if (invals > invals_at_core || t - step_t > 3.0) {
			res(invals > invals_at_core, "SD_INVAL since the last core change: %u (total %u)",
			    invals - invals_at_core, invals);
			next_step();
		}
	} else if (!strcmp(op, "end")) {
		finish();
	} else {
		res(0, "unknown step '%s'", steps[cur]);
		next_step();
	}
}

static void next_step(void)
{
	cur++;
	phase = 0;
	step_t = tnow();
}

static void status_frame(uint8_t *rx, unsigned len)
{
	memset(rx, 0, len);
	if (tnow() < away_until) {           /* configuring: MISO floats high */
		memset(rx, 0xFF, len);
		return;
	}
	uint8_t *r = rx + 2;
	if (len < 2 + 22)
		return;
	r[0] = 0x4D; r[1] = 0x65; r[2] = 4; r[3] = flags; r[4] = seq;
	r[5] = lba >> 24; r[6] = lba >> 16; r[7] = lba >> 8; r[8] = lba;
	r[13] = sdcmds; r[14] = lastcmd;
	if (len >= 2 + 53)
		r[52] = core_id;
	if (len >= 2 + 66 && core_id == 5) {
		r[64] = 'X';
		r[65] = x16ver;
	}
	if (len >= 2 + 58) {
		unsigned v = 0;
		for (int i = 0; i < 16; i++)
			v |= slot[i].valid << i;
		r[54] = v >> 8; r[55] = v; r[56] = hits >> 8; r[57] = hits;
	}
}

static void transfer(const uint8_t *tx, uint8_t *rx, unsigned len)
{
	static uint8_t dummy[8192];
	if (!rx)
		rx = dummy;
	if (tnow() < away_until) {
		memset(rx, 0xFF, len);
		return;
	}
	switch (tx[0]) {
	case 0x01:
		tick();
		status_frame(rx, len);
		break;
	case 0x10:                                   /* SD_PUT: the read answer */
		if (rd_state == 1 && len >= 513) {
			memcpy(rd_got, tx + 1, 512);
			flags = (flags & ~0x01) | 0x02;
			rd_state = 2;
		}
		memset(rx, 0, len);
		break;
	case 0x16:                                   /* SD_WNAK: the write refused */
		if (flags & 0x04) {
			flags &= ~0x04;
			if (wr_state == 1)
				wr_state = 3;
		}
		memset(rx, 0, len);
		break;
	case 0x13:                                   /* SD error answer */
		if (rd_state == 1) {
			flags = (flags & ~0x01) | 0x20;
			rd_state = 3;
		}
		memset(rx, 0, len);
		break;
	case 0x11:                                   /* SD_GET: the captured write block */
		memset(rx, 0, len);
		if (len >= 514)
			memcpy(rx + 2, wbuf, 512);
		break;
	case 0x12:                                   /* SD_WACK */
		if (flags & 0x04) {
			flags &= ~0x04;
			if (wr_state == 1)
				wr_state = 2;
		}
		memset(rx, 0, len);
		break;
	case 0x14: {                                 /* SD_PREF: slot, n, lba, n blocks */
		unsigned s = tx[1], n = tx[2];
		uint32_t l = (uint32_t)tx[3] << 24 | tx[4] << 16 | tx[5] << 8 | tx[6];
		for (unsigned i = 0; i < n && s + i < 16 && 7 + (i + 1) * 512 <= len; i++) {
			slot[s + i].valid = 1;
			slot[s + i].tag = l + i;
			memcpy(slot[s + i].d, tx + 7 + i * 512, 512);
		}
		memset(rx, 0, len);
		break;
	}
	case 0x15:                                   /* SD_INVAL */
		memset(slot, 0, sizeof slot);
		invals++;
		memset(rx, 0, len);
		break;
	default:
		memset(rx, 0, len);
	}
}

int fake_ioctl(int fd, unsigned long req, ...)
{
	va_list ap;
	va_start(ap, req);
	void *arg = va_arg(ap, void *);
	va_end(ap);
	if (req == SPI_IOC_MESSAGE(1)) {
		struct spi_ioc_transfer *t = arg;
		transfer((const uint8_t *)(uintptr_t)t->tx_buf, (uint8_t *)(uintptr_t)t->rx_buf, t->len);
		return 0;
	}
	if (req == SPI_IOC_WR_MODE || req == SPI_IOC_WR_BITS_PER_WORD || req == SPI_IOC_WR_MAX_SPEED_HZ)
		return 0;
	return syscall(SYS_ioctl, fd, req, arg);
}

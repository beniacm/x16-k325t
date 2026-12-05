#!/usr/bin/env python3
"""Offline test of m65io's X16 partition window (no module, no FPGA): m65io.c is built with
fake_bridge.c (an rk_bridge v4 + a scripted core behind it) and run against small test cards.

  test_m65io_window.py <m65io.c> <work dir>          the scenarios below must PASS
  test_m65io_window.py --controls <m65io.c> <dir>    + five copies with one deliberate defect each,
                                                     every one must FAIL at least one scenario

Test card (64 MiB): every sector n holds "SECT" + n; MBR p1 0C 2048+40000, p2 41 100000+30000,
p3 DA 45056+50000 (window sector 0 = an MBR with one 0C entry at 2048 = the X16's own layout).
X16 image (4 MiB): every sector n holds "X16I" + n."""
import os, re, shutil, struct, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
CARD_SECT, X16_SECT = 131072, 8192
P3S, P3L = 45056, 50000


def sector(tag, n):
    b = bytearray(tag + struct.pack("<Q", n))
    b += bytes(((n * 31 + i) & 0xFF) for i in range(len(b), 512))
    return bytes(b)


def entry(t, s, l, boot=0):
    return bytes([boot, 0xFE, 0xFF, 0xFF, t, 0xFE, 0xFF, 0xFF]) + struct.pack("<II", s, l)


def mbr(entries):
    m = bytearray(512)
    for i, e in enumerate(entries):
        m[446 + 16 * i:462 + 16 * i] = e
    m[510:512] = b"\x55\xAA"
    return bytes(m)


def make_card(path, p3=(0xDA, P3S, P3L)):
    with open(path, "wb") as f:
        for n in range(CARD_SECT):
            f.write(sector(b"SECT", n))
        f.seek(0)
        f.write(mbr([entry(0x0C, 2048, 40000), entry(0x41, 100000, 30000), entry(*p3) if p3 else bytes(16)]))
        f.seek(P3S * 512)
        f.write(mbr([entry(0x0C, 2048, P3L - 2048)]))


def make_x16(path):
    with open(path, "wb") as f:
        for n in range(X16_SECT):
            f.write(sector(b"X16I", n))


def wblock(l, sig):
    d = bytearray(512)
    d[0:4] = b"WRIT"
    d[4:8] = struct.pack("<I", l)
    for i in range(8, 510):
        d[i] = (l * 7 + i) & 0xFF
    d[510:512] = b"\x55\xAA" if sig else b"\x11\x22"
    return bytes(d)


def rd(path, n):
    with open(path, "rb") as f:
        f.seek(n * 512)
        return f.read(512)


S1 = """
wait 1.0
read 0 abs:0
read 45056 abs:45056
read 131071 abs:131071
read 131072 err
core 5
wait 0.5
inval
read 0 abs:45056
read 49999 abs:95055
read 50000 err
readseq 100 30 45156
wait 2.5
write 10 0 ack
write 2048 0 refused
core 1
wait 0.5
inval
read 0 abs:0
read 45066 abs:45066
core 5
wait 2.5
write 50005 1 refused
wait 1.0
end
"""
S_IMAGE = """
wait 1.0
core 5
wait 0.5
read 0 file:0
read 8191 file:8191
read 8192 err
end
"""
S_NOCARD = """
wait 1.0
core 5
wait 2.5
read 0 err
write 3 1 refused
end
"""
S_NAK = """
wait 1.0
core 5 4
wait 2.5
write 10 0 ack
write 2048 0 nak
write 50005 1 nak
write 11 0 ack
core 5 3
wait 2.5
write 2048 0 refused
end
"""
SCENARIOS = [
    # name, p3 entry (None = empty), env, script, extra checks
    ("window", (0xDA, P3S, P3L), {"M65_X16_PART": "3", "M65_X16_IMAGE": "x16"}, S1, "window"),
    ("wrong type -> image", (0x0C, P3S, P3L), {"M65_X16_PART": "3", "M65_X16_IMAGE": "x16"}, S_IMAGE, ""),
    ("overlaps p1 -> image", (0xDA, 40000, 50000), {"M65_X16_PART": "3", "M65_X16_IMAGE": "x16"}, S_IMAGE, ""),
    ("past the card end -> image", (0xDA, P3S, 90000), {"M65_X16_PART": "3", "M65_X16_IMAGE": "x16"}, S_IMAGE, ""),
    ("empty entry, no image -> no card", None, {"M65_X16_PART": "3"}, S_NOCARD, ""),
    ("no M65_X16_PART -> image", (0xDA, P3S, P3L), {"M65_X16_IMAGE": "x16"}, S_IMAGE, ""),
    ("SD_WNAK (X16 interface v4)", (0xDA, P3S, P3L), {"M65_X16_PART": "3", "M65_X16_IMAGE": "x16"}, S_NAK, "nak"),
]

CONTROLS = [
    ("window offset ignored", "return (off_t)((img_base + lba) * 512);", "return (off_t)(lba * 512);"),
    ("no SD_INVAL on a core change", "\tserved_core = core;\n\tmemset(pfs, 0, sizeof pfs);              /* nothing cached from the other card / bitstream */\n\tpf_seen = 0xFFFFFFFFu;\n\tinval_pending = pf_on;",
     "\tserved_core = core;\n\tmemset(pfs, 0, sizeof pfs);              /* nothing cached from the other card / bitstream */\n\tpf_seen = 0xFFFFFFFFu;"),
    ("writes outside the window acked", "} else if (served_core == X16_CORE_ID) {", "} else if (0) {"),
    ("read-ahead without the window offset", "pread(img_fd, tx + 7, n * 512, img_off(p->next))",
     "pread(img_fd, tx + 7, n * 512, (off_t)p->next * 512)"),
    ("partition type not checked", "if (e[4] != x16_part_type) {", "if (0) {"),
    ("no SD_WNAK", "\tif (served_core != X16_CORE_ID || x16_ifver < 4)\n\t\treturn;", "\treturn;"),
    ("SD_WNAK without the version check", "\tif (served_core != X16_CORE_ID || x16_ifver < 4)\n\t\treturn;",
     "\tif (served_core != X16_CORE_ID)\n\t\treturn;"),
]


def build(src, out):
    r = subprocess.run(["gcc", "-O2", "-Wall", "-include", os.path.join(HERE, "fake_bridge.h"), "-o", out,
                        src, os.path.join(HERE, "fake_bridge.c")], capture_output=True, text=True)
    if r.returncode:
        print(r.stderr)
        raise SystemExit("build failed: " + src)


def run_all(binary, work, verbose=True):
    fails = 0
    x16 = os.path.join(work, "x16.img")
    make_x16(x16)
    for i, (name, p3, env, script, extra) in enumerate(SCENARIOS):
        card = os.path.join(work, "card%d.img" % i)
        make_card(card, p3)
        orig = {n: rd(card, n) for n in (10, P3S + 10, P3S + 2048, 50005, P3S + 50005)}
        sp = os.path.join(work, "script%d.txt" % i)
        open(sp, "w").write(script)
        stats = os.path.join(work, "stats%d" % i)
        e = dict(os.environ, FAKE_SCRIPT=sp, FAKE_CARD=card, FAKE_X16=x16)
        e.pop("M65_CARD", None)
        for k, v in env.items():
            e[k] = x16 if v == "x16" else v
        r = subprocess.run([binary, "-d", "/dev/null", "-i", card, "-S", stats, "-p", str(46000 + os.getpid() % 1000 + i),
                            "-e", "none"], env=e, capture_output=True, text=True, timeout=120)
        ok = r.returncode == 0 and "FAKE RESULT PASS" in r.stderr
        notes = []
        if extra == "window":
            checks = [(rd(card, P3S + 10) == wblock(10, 0), "the X16's write of its sector 10 is at card sector P3+10"),
                      (rd(card, 10) == orig[10], "card sector 10 untouched"),
                      (rd(card, P3S + 2048) == orig[P3S + 2048], "refused boot sector (relative 2048) untouched"),
                      (rd(card, 50005) == orig[50005] and rd(card, P3S + 50005) == orig[P3S + 50005],
                       "refused write outside the window: nothing written")]
            st = open(stats).read() if os.path.exists(stats) else ""
            checks.append(("img=%s#p3@%d+%d" % (card, P3S, P3L) in st, "stats: img=<card>#p3@45056+50000"))
            for c, what in checks:
                notes.append("    %-4s %s" % ("ok" if c else "FAIL", what))
                ok &= c
        if extra == "nak":
            st = open(stats).read() if os.path.exists(stats) else ""
            checks = [(rd(card, P3S + 2048) == orig[P3S + 2048], "NAKed boot sector (relative 2048) untouched"),
                      (rd(card, 50005) == orig[50005] and rd(card, P3S + 50005) == orig[P3S + 50005],
                       "NAKed write outside the window: nothing written"),
                      (rd(card, P3S + 11) == wblock(11, 0), "the write after the NAKs is served"),
                      (" wr_nak=2 " in st, "stats: wr_nak=2 (the v3 bitstream's refusal is not a NAK)"),
                      ("lba=2048 seq=" in r.stdout and "outside the X16 card): SD_WNAK sent" in r.stdout,
                       "log: LBA and reason of each SD_WNAK")]
            for c, what in checks:
                notes.append("    %-4s %s" % ("ok" if c else "FAIL", what))
                ok &= c
        fails += not ok
        if verbose:
            print("%-36s %s" % (name, "PASS" if ok else "FAIL"))
            for l in r.stderr.splitlines():
                if l.startswith("FAKE") and (not ok or "FAIL" in l):
                    print("    " + l)
            for n in notes:
                print(n)
            if not ok:
                for l in r.stdout.splitlines():
                    if "X16" in l or "core" in l or "write" in l:
                        print("    | " + l)
        os.unlink(card)
    return fails


def main():
    args = sys.argv[1:]
    controls = args and args[0] == "--controls"
    if controls:
        args = args[1:]
    src, work = args
    os.makedirs(work, exist_ok=True)
    binary = os.path.join(work, "m65io_fake")
    build(src, binary)
    print("== patched m65io.c (%s)" % src)
    fails = run_all(binary, work)
    print("M65IO WINDOW TEST %s (%d scenario failures)" % ("PASS" if not fails else "FAIL", fails))
    total = 1 if fails else 0
    if controls:
        s = open(src).read()
        for name, a, b in CONTROLS:
            assert s.count(a) == 1, name
            csrc = os.path.join(work, "m65io_control.c")
            open(csrc, "w").write(s.replace(a, b))
            build(csrc, binary)
            f = run_all(binary, work, verbose=False)
            print("control %-40s %s (%d scenarios failed)" % ("'%s'" % name, "DETECTED" if f else "NOT DETECTED", f))
            total += not f
    sys.exit(1 if total else 0)


if __name__ == "__main__":
    main()

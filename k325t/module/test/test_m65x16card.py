#!/usr/bin/env python3
"""Offline test of m65x16card.py (m65d's `x16card` command) on a synthetic card with the X16
partition (made by test_x16part.sh's sequence: shrink, addp3, format).
Usage: test_m65x16card.py <work dir>   (needs mkfs.fat and mtools)"""
import hashlib, json, os, shutil, struct, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, ".."))
import x16part
import m65x16card as C

fails = 0
def check(ok, what):
    global fails
    print("  %-66s %s" % (what, "ok" if ok else "FAIL"))
    fails += not ok


def make_card(work):
    card = os.path.join(work, "card.img")
    with open(card, "wb") as f:
        f.truncate(1024 * 1024 * 1024)
        m = bytearray(512)
        def ent(i, t, s, l): m[446 + 16 * i:462 + 16 * i] = bytes([0, 0, 0, 0, t, 0, 0, 0]) + struct.pack("<II", s, l)
        ent(0, 0x0C, 2048, 1000000); ent(1, 0x41, 2000000, 97152); ent(2, 0xDA, 1003520, 996480)
        m[510:512] = b"\x55\xAA"
        f.seek(0); f.write(m)
        inner = bytearray(512)
        inner[446:462] = bytes([0, 0, 0, 0, 0x0C, 0, 0, 0]) + struct.pack("<II", 2048, 996480 - 2048)
        inner[510:512] = b"\x55\xAA"
        f.seek(1003520 * 512); f.write(inner)
    subprocess.run(["mkfs.fat", "-F", "32", "-S", "512", "-s", "8", "-f", "2", "-R", "32", "-h", "2048", "-n", "X16",
                    "--offset=%d" % (1003520 + 2048), "-I", card, str((996480 - 2048) // 2)],
                   check=True, capture_output=True)
    return card


def main():
    work = sys.argv[1]
    shutil.rmtree(work, ignore_errors=True)
    os.makedirs(work)
    card = make_card(work)
    C.UPLOAD = os.path.join(work, "upload")
    C.UPLOAD_OUT = C.UPLOAD + "/out"
    C.STATS = os.path.join(work, "stats")
    open(C.STATS, "w").write("rd=1 wr=5 img=x\n")
    C.setup_dirs()
    holds = []
    running = [True]
    hold = lambda on: holds.append(on)
    cmd = lambda *a: C.command(card, list(a), hold, lambda: running[0])

    print("1  empty card")
    r = cmd("ls")
    d = json.loads(r[3:]) if r.startswith("ok ") else {}
    check(r.startswith("ok ") and d.get("entries") == [] and d.get("free", 0) > 400e6, "ls: empty root, free %s" % d.get("free"))
    r = cmd("df")
    check(r.startswith("ok ") and json.loads(r[3:])["cluster"] == 4096, "df: 4 KB clusters (%s)" % r[:80])

    print("2  put while the X16 runs: held, released, file there")
    data = bytes((i * 37) & 0xFF for i in range(300000))
    open(os.path.join(C.UPLOAD, "DEMO.PRG"), "wb").write(data)
    r = cmd("put", "DEMO.PRG")
    check(r == "ok put DEMO.PRG 300000 bytes; X16 restarted", "reply: %s" % r)
    check(holds == [True, False], "machine held for the write, then released (%s)" % holds)
    check(not os.path.exists(os.path.join(C.UPLOAD, "DEMO.PRG")), "the upload is deleted after the put")
    r = cmd("get", "DEMO.PRG")
    parts = r.split()
    check(r.startswith("ok ") and parts[3] == hashlib.md5(data).hexdigest() and int(parts[2]) == len(data),
          "get: same size and md5 (%s)" % r[:60])
    r = cmd("ls")
    names = [e["name"] for e in json.loads(r[3:])["entries"]]
    check(names == ["DEMO.PRG"], "ls: DEMO.PRG (%s)" % names)

    print("3  while another core runs: no hold")
    holds.clear(); running[0] = False
    r = cmd("mkdir", "GAMES")
    check(r == "ok mkdir GAMES" and holds == [], "mkdir without a hold (%s, %s)" % (r, holds))
    open(os.path.join(C.UPLOAD, "A.BAS"), "wb").write(b"10 PRINT 1\n")
    r = cmd("put", "A.BAS", "GAMES")
    r2 = cmd("ls", "GAMES")
    check(r.startswith("ok put A.BAS") and "A.BAS" in r2, "put into a directory, ls GAMES (%s)" % r2[:80])
    r = cmd("rm", "DEMO.PRG")
    check(r == "ok rm DEMO.PRG" and "DEMO.PRG" not in cmd("ls"), "rm")

    r = cmd("rm", "GAMES")
    check(r.startswith("err") and "not empty" in r and "GAMES" in cmd("ls"), "rm of a directory with files: refused, kept (%s)" % r[:70])
    cmd("rm", "GAMES/A.BAS")
    r = cmd("rm", "GAMES")
    check(r == "ok rm GAMES (empty directory)" and "GAMES" not in cmd("ls"), "rm of an empty directory (%s)" % r)
    check(cmd("rm", "NOPE").startswith("err x16card rm: no such"), "rm of a missing name: err")

    print("3b long file names (CMDR-DOS writes every name as a long name)")
    open(os.path.join(C.UPLOAD, "longname_test.prg"), "wb").write(b"\x01\x08hello")
    r = cmd("put", "longname_test.prg")
    names = [e["name"] for e in json.loads(cmd("ls")[3:])["entries"]]
    check(r.startswith("ok put") and "longname_test.prg" in names, "ls shows the long name (%s)" % names)
    r = cmd("get", "LONGNAME_TEST.PRG")
    check(r.startswith("ok ") and r.split()[2] == "7", "get by the long name, case-insensitive as CMDR-DOS (%s)" % r[:60])
    cmd("mkdir", "Long Directory Name")
    open(os.path.join(C.UPLOAD, "X.PRG"), "wb").write(b"\x01\x08x")
    r1 = cmd("put", "X.PRG", "Long Directory Name")
    r2 = cmd("ls", "long directory name")
    check(r1.startswith("ok put") and '"X.PRG"' in r2, "a directory with a long name: put into it, ls it (%s)" % r2[:70])
    check(cmd("rm", "Long Directory Name/X.PRG").startswith("ok rm") and cmd("rm", "Long Directory Name") == "ok rm Long Directory Name (empty directory)"
          and cmd("rm", "longname_test.prg").startswith("ok rm"), "rm by long names (file, then the empty directory)")
    print("3d package 4: paths as the rest of the line, plain local copy names, short names")
    scmd = lambda line: C.command(card, line, hold, lambda: running[0])
    xc = C.X16Card(card, hold, lambda: False)
    src = os.path.join(work, "mg.bin"); open(src, "wb").write(b"\x01\x08my game")
    xc._write([["mcopy", src, "::/MY GAME.PRG"], ["mcopy", src, "::/x$(id);.prg"]])
    ents = json.loads(scmd("ls")[3:])["entries"]
    e = [x for x in ents if x["name"] == "MY GAME.PRG"]
    check(len(e) == 1 and e[0].get("short", "").startswith("MYGAME~") and e[0]["short"] != e[0]["name"],
          "ls: name 'MY GAME.PRG' + short %s" % (e[0].get("short") if e else None))
    check(all("short" not in x for x in ents if x["name"] in ("DEMO.PRG",)) and
          all(x.get("short") != x["name"] for x in ents), "short only where it differs from name")
    r = scmd("get MY GAME.PRG")
    w = r.split(" ", 4)
    plain = len(w) == 5 and __import__("re").fullmatch(r"[A-Za-z0-9_][A-Za-z0-9._~-]*", os.path.basename(w[1]))
    check(r.startswith("ok ") and plain and w[4] == "MY GAME.PRG" and open(w[1], "rb").read() == b"\x01\x08my game",
          "get 'MY GAME.PRG': plain local name %s, the card's name at the end" % (os.path.basename(w[1]) if len(w) > 1 else r))
    r = scmd("get %s" % e[0]["short"]) if e else "err"
    check(r.startswith("ok ") and r.endswith(" MY GAME.PRG"), "get by the 8.3 name (%s)" % r[-40:])
    r = scmd("get x$(id);.prg")
    w = r.split(" ", 4)
    check(r.startswith("ok ") and __import__("re").fullmatch(r"\d{3}_[A-Za-z0-9._~-]+", os.path.basename(w[1])) and
          w[4] == "x$(id);.prg", "a name with $ ( ) ; on the card: local copy %s (no shell characters)" % os.path.basename(w[1]))
    for i in range(20):
        scmd("get MY GAME.PRG")
    n_out = len(os.listdir(C.UPLOAD_OUT))
    check(n_out <= C.OUT_KEEP, "local copies kept: %d (<= %d)" % (n_out, C.OUT_KEEP))
    r = scmd("mkdir My Games  ")
    open(os.path.join(C.UPLOAD, "Z.PRG"), "wb").write(b"\x01\x08z")
    r2 = scmd("put Z.PRG my games")
    r3 = scmd("ls My Games")
    check(r == "ok mkdir My Games" and r2.startswith("ok put Z.PRG") and '"Z.PRG"' in r3,
          "mkdir / put / ls with a directory name with blanks (%s | %s)" % (r, r3[:60]))
    open(os.path.join(C.UPLOAD, "Q.PRG"), "wb").write(b"q")
    check(scmd("put Q.PRG NO SUCH DIR").startswith("err") and os.path.exists(os.path.join(C.UPLOAD, "Q.PRG")),
          "put into a missing directory: err, upload kept")
    check(scmd("put a;b").startswith("err") and scmd("put .").startswith("err"), "put: upload names other than [A-Za-z0-9._-] refused")
    check(scmd("rm MY GAME.PRG") == "ok rm MY GAME.PRG" and scmd("rm My Games/Z.PRG").startswith("ok rm")
          and scmd("rm my games").startswith("ok rm") and scmd("rm x$(id);.prg").startswith("ok rm"),
          "rm by names with blanks / special characters")
    names = [x["name"] for x in json.loads(scmd("ls")[3:])["entries"]]
    check(not any(n in names for n in ("MY GAME.PRG", "My Games", "x$(id);.prg")), "all gone (%s)" % names)

    real = os.environ.get("X16CARD_CMDRDOS")
    if real:
        # a card image written by the real CMDR-DOS (sim/x16b's write suite, X16B_SD_OUT): its names
        print("3c names written by CMDR-DOS in the simulation (%s)" % real)
        d = x16part.Dev(real)
        f = x16part.Fat(d, 2048)
        names = sorted(p for p, size, first, isdir in f.walk())
        check("/BIG.BIN" in names and "/TESTDIR" in names and "/WT2.PRG" in names,
              "BIG.BIN, TESTDIR, WT2.PRG found by their long names (%s)" % names)
        snap = os.environ.get("X16CARD_SNAP")
        if snap:
            for p, size, first, isdir in f.walk():
                if p == "/BIG.BIN":
                    import hashlib as H
                    data = open(snap, "rb").read()
                    got = bytearray()
                    fat, cl, left = f.entries(), first, size
                    while left > 0:
                        n = min(left, f.b["spc"] * 512)
                        got += d.read(f.base + f.b["data"] + (cl - 2) * f.b["spc"], f.b["spc"])[:n]
                        left -= n
                        cl = fat[cl] & 0x0FFFFFFF
                    # the snapshot is taken before BSAVE is typed; the command's own filename string
                    # lands at the top of BASIC's string space ($9EF0-$9EFF), so that part may differ
                    same = got[:len(data) - 16] == data[:-16]
                    check(size == len(data) and same,
                          "BIG.BIN (39,680 bytes, > one 32 KB cluster) = the RAM it was saved from ($0400-$9EEF)")

    print("4  refusals and the consistency check")
    check(cmd("put", "../etc").startswith("err"), "bad upload name refused")
    check(cmd("get", "NOPE.PRG").startswith("err"), "missing file: err")
    check(cmd("ls", "../x").startswith("err"), "bad path refused")
    real = C._stats
    n = [0]
    def moving():
        n[0] += 1
        return {"wr": str(n[0])}
    C._stats = moving
    r = cmd("ls")
    C._stats = real
    check(r.startswith("err") and "busy" in r, "the X16 writing during every read -> busy (%s)" % r[:60])
    r = subprocess.run(["fsck.vfat", "-n", "--help"], capture_output=True)
    # the X16 FAT stays clean after all the operations
    with open(card, "rb") as f:
        f.seek((1003520 + 2048) * 512)
        img = f.read((996480 - 2048) * 512)
    fs = os.path.join(work, "x16fs.img")
    open(fs, "wb").write(img)
    r = subprocess.run(["fsck.vfat", "-n", fs], capture_output=True, text=True)
    check(r.returncode == 0, "fsck.vfat -n on the X16 FAT: clean (%s)" % r.stdout.strip().splitlines()[-1])
    os.unlink(fs)
    print("TEST_M65X16CARD %s (%d failures)" % ("PASS" if not fails else "FAIL", fails))
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()

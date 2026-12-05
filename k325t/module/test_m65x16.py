#!/usr/bin/env python3
"""Offline test of the module-side X16 support (no module, no FPGA):
  1  evdev -> IBM key numbers (cross-checked with known key numbers of the X16 KERNAL / SMC)
  2  ROM load against a model of rk_bridge + the x16_mailbox (2 slots, drained by the "core"):
     the reassembled ROM equals the file, the machine is held during the load, no frame > 2047
  3  RTC_SET payload (BCD), mouse packet
  4  the patched daemon files compile (python) and the patched m65io.c compiles (gcc), if given
  5  the patched m65input.InputHub in core-5 mode: key numbers, system keys, mouse packets
  6  the patched m65d's type / key / keys on core 5 (if the patch is in the given m65d.py)
  7  board top 3: SNES pad words, pad order, NVRAM preload / write-back limits, power-off / reset requests
  2c package 4: RAM peek (interface version 5) and x16state against the model, the key log;
     6 also: x16peek / x16state / x16keylog commands of the patched m65d
Usage: test_m65x16.py [<dir with patched m65d.py m65input.py m65io.c>]"""
import os, py_compile, random, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import m65x16 as X

fails = 0
def check(ok, what):
    global fails
    print("  %-60s %s" % (what, "ok" if ok else "FAIL"))
    fails += not ok

print("1  key numbers")
known = {30: 31, 2: 2, 11: 11, 28: 43, 57: 61, 42: 44, 54: 57, 29: 58, 56: 60, 1: 110, 59: 112,
         65: 118, 88: 123, 58: 30, 14: 15, 15: 16, 16: 17, 44: 46, 53: 55, 103: 83, 108: 84,
         105: 79, 106: 89, 102: 80, 111: 76, 104: 85, 100: 62, 97: 64}
bad = [(ev, X.EVDEV_IBM.get(ev), k) for ev, k in known.items() if X.EVDEV_IBM.get(ev) != k]
check(not bad, "known key numbers (%d keys) %s" % (len(known), bad if bad else ""))
check(X.ibm_key(30, False) == 31 | 0x80 and X.ibm_key(0x1FF, True) is None, "release bit, unknown key")
check(len(set(X.EVDEV_IBM.values())) == len(X.EVDEV_IBM), "no two keys share a number")

print("2  ROM load through a bridge / mailbox model")
class Model:
    """rk_bridge STATUS + CORE_PUT and the x16_mailbox: 2 slots; the core drains one slot per poll"""
    def __init__(self):
        self.slots = []                  # frames waiting
        self.rom = bytearray(X.ROM_SIZE)
        self.rom_bytes = 0
        self.ctrl = 0
        self.max_frame = 0
        self.hold_seen = []
        self.waiting = True
        self.halted = False
        self.ram = {}
        self.ver = 1
        self.peek_addr, self.peek_cnt, self.peek_buf = 0, 0, bytes(64)
        self.peek_delay = 0               # STATUS polls before the answer shows
    def drain(self):
        if not self.slots: return
        f = self.slots.pop(0)
        if f[0] == X.SUB_HALT:
            self.halted = bool(f[1] & 1)
        if f[0] == X.SUB_PEEK and self.ver >= 5:
            a = f[1] << 8 | f[2]
            self.peek_pending = (a, self.peek_delay)
        if f[0] == X.SUB_RAM_WRITE and self.halted:
            a = f[1] << 16 | f[2] << 8 | f[3]
            for i, b in enumerate(f[4:]):
                self.ram[a + i] = b
        if f[0] == X.SUB_ROM and self.ctrl & 1:
            a = f[1] << 16 | f[2] << 8 | f[3]
            self.rom[a:a + len(f) - 4] = f[4:]
            self.rom_bytes += len(f) - 4
            if self.rom_bytes >= X.ROM_SIZE: self.waiting = False
    def xfer2(self, tx):
        if tx[0] == 0x01:
            self.drain()
            r = [0] * len(tx)
            st = r[2:]
            st[0], st[1], st[52] = 0x4D, 0x65, 5
            st[60] = (0x20 if self.waiting else 0) | (0x08 if self.rom_bytes >= X.ROM_SIZE else 0) | (0x10 if self.ctrl & 1 else 0) | (0x80 if self.halted else 0)
            st[61] = 2 - len(self.slots)
            st[64], st[65] = ord("X"), self.ver
            st[68], st[69], st[70] = self.rom_bytes >> 16 & 255, self.rom_bytes >> 8 & 255, self.rom_bytes & 255
            pp = getattr(self, "peek_pending", None)
            if pp:
                if pp[1] > 0:
                    self.peek_pending = (pp[0], pp[1] - 1)
                else:
                    a = pp[0]
                    self.peek_addr, self.peek_cnt = a, (self.peek_cnt + 1) & 255
                    self.peek_buf = bytes(self.ram.get(a + i, 0) if a + i < 0x9F00 else 0 for i in range(64))
                    self.peek_pending = None
            if len(st) >= 220:
                st[152], st[153], st[154] = self.peek_addr >> 8, self.peek_addr & 255, self.peek_cnt
                st[156:220] = list(self.peek_buf)
            return r[:2] + st
        if tx[0] == 0x90:
            n = tx[1] << 8 | tx[2]
            assert n == len(tx) - 3
            self.max_frame = max(self.max_frame, n)
            if len(self.slots) < 2: self.slots.append(bytes(tx[3:]))
            return [0] * len(tx)
        raise AssertionError(hex(tx[0]))
class Br:
    def __init__(self, m): self.spi = m
m = Model()
rom = bytes(random.Random(5).randrange(256) for _ in range(X.ROM_SIZE))
romf = os.path.join(os.environ.get("TMPDIR_X16", HERE), "test_rom.bin.tmp")
open(romf, "wb").write(rom)
x = X.X16(Br(m), romf, log=lambda s: print("   ", s))
def hold(on):
    m.ctrl = (m.ctrl | 1) if on else (m.ctrl & ~1); m.hold_seen.append(on)
st = x.status()
check(x.is_x16(st) and st["flags"] & 0x20, "core 5 waits for a ROM")
ok = x.load_rom(hold)
os.unlink(romf)
check(ok and bytes(m.rom) == rom, "ROM reassembled byte for byte")
check(m.hold_seen == [True, False] and not m.ctrl & 1, "machine held during the load, released after")
check(m.max_frame <= 2047, "largest frame %d bytes <= 2047" % m.max_frame)

print("2b x16prg: a PRG into RAM with the CPU halted")
m2 = Model(); m2.ver = 3; m2.waiting = False
x2 = X.X16(Br(m2), "", log=lambda s: None)
basic = bytes([0x01, 0x08, 0x0A, 0x08, 0x0A, 0x00, 0x99, 0x36, 0xAC, 0x37, 0x00, 0x00, 0x00])
la = x2.load_prg(basic)
end = 0x0801 + len(basic) - 2
ok = la == 0x0801 and all(m2.ram.get(0x0801 + i) == b for i, b in enumerate(basic[2:]))
ptr = [m2.ram.get(0x03E1 + i) for i in range(6)]
check(ok and ptr == [end & 0xFF, end >> 8] * 3 and not m2.halted,
      "BASIC PRG at $0801: bytes written, VARTAB/ARYTAB/STREND = $%04X, CPU released" % end)
big = bytes([0x00, 0x10]) + bytes((i * 13) & 0xFF for i in range(5000))
x2.load_prg(big)
check(all(m2.ram.get(0x1000 + i) == big[2 + i] for i in range(5000)) and m2.ram.get(0x03E1) == ptr[0],
      "ML PRG at $1000, 5000 bytes over 3 frames; BASIC pointers untouched")
try:
    x2.load_prg(bytes([0x00, 0x9E]) + bytes(0x200)); bad = False
except ValueError:
    bad = True
check(bad, "a PRG reaching past $9EFF is refused")

print("2c RAM peek, x16state, key log")
m3 = Model(); m3.ver = 5; m3.waiting = False; m3.peek_delay = 3
m3.ram.update({0x037B: 0, 0x0400: 77})
for i in range(200):
    m3.ram[0x1000 + i] = (i * 7) & 255
x3 = X.X16(Br(m3), "", log=lambda s: None)
check(x3.peek(0x037B) == b"\x00" and x3.peek(0x0400, 1) == bytes([77]), "peek $037B = 00, $0400 = 77 (answer after 3 polls)")
check(x3.peek(0x1000, 150) == bytes((i * 7) & 255 for i in range(150)), "peek 150 bytes = 3 PEEK frames, in order")
check(x3.peek(0x9EF0, 32) == bytes(m3.ram.get(0x9EF0 + i, 0) for i in range(16)) + bytes(16), "peek across $9F00: 0 from there")
check(x3.state()[0] == "input", "state: blnsw 0 -> input")
m3.ram[0x037B] = 0xFF
check(x3.state()[0] == "running", "state: blnsw FF -> running")
m3.halted = True; s1 = x3.state()[0]; m3.halted = False
m3.ctrl = 1; s2 = x3.state()[0]; m3.ctrl = 0
m3.waiting = True; s3 = x3.state()[0]; m3.waiting = False
check((s1, s2, s3) == ("halted", "reset", "norom"), "state: halted / reset / norom from STATUS 60 (%s %s %s)" % (s1, s2, s3))
m3.peek_delay = 10 ** 9
try:
    x3.peek(0x0400, 1, timeout=0.05); late = False
except RuntimeError:
    late = True
m3.peek_delay = 0; m3.peek_pending = None
check(late, "no answer -> error, never stale bytes")
m4 = Model(); m4.ver = 3; m4.waiting = False
x4 = X.X16(Br(m4), "", log=lambda s: None)
try:
    x4.peek(0x037B); old = False
except RuntimeError as e:
    old = "version" in str(e)
check(old and x4.state()[0] == "unknown", "interface version 3: peek refused, state unknown")
for v in ("$037B", "0x037b", "37B"):
    assert X.parse_addr(v) == 0x037B
try:
    X.parse_addr("$10000"); pa = False
except ValueError:
    pa = True
check(pa, "addresses: $037B / 0x037b / 37B; $10000 refused")
x3.keys([31, 31 | 0x80], "usb")
x3.keys(list(range(40)))
kl = list(x3.keylog)
check(len(kl) == X.KEYLOG_LEN and kl[-1][1] == 39 and kl[-1][2] == "cmd" and kl[0][1] == 8,
      "key log: the last %d codes with source" % X.KEYLOG_LEN)

print("3  RTC and mouse")
tm = time.struct_time((2026, 12, 4, 12, 34, 56, 4, 338, 0))      # Friday
check(X.rtc_payload(tm) == bytes([4, 0x56, 0x34, 0x12, 5, 0x04, 0x12, 0x26]), "RTC_SET payload (BCD, Mon = 1)")
check(X.mouse_packet(-3, 2, 1) == bytes([0x19, 0xFD, 0x02]), "mouse packet")
check(X.text_keys('6*"') == [[7], [135], [44, 9], [137, 172], [44, 41], [169, 172]],
      "typing helper (the bench's key numbers, Shift around * and \")")

if len(sys.argv) > 1:
    d = sys.argv[1]
    print("4  patched daemon files in %s" % d)
    for f in ("m65d.py", "m65input.py"):
        try:
            py_compile.compile(os.path.join(d, f), doraise=True); check(True, "%s compiles" % f)
        except py_compile.PyCompileError as e:
            check(False, "%s: %s" % (f, e))
    if os.path.exists(os.path.join(d, "m65io.c")):
        r = subprocess.run(["gcc", "-O2", "-Wall", "-Werror", "-o", "/dev/null", os.path.join(d, "m65io.c")],
                           capture_output=True, text=True)
        check(r.returncode == 0, "m65io.c compiles with -Wall -Werror %s" % r.stderr[:200])
    else:
        print("  (no m65io.c in %s: unchanged in this package, compile check skipped)" % d)

    print("5  the patched input hub with core 5 (key and mouse events as evdev delivers them)")
    sys.path.insert(0, d)
    import importlib
    sys.modules.pop("m65x16", None)
    inp_mod = importlib.import_module("m65input")
    hub = inp_mod.InputHub({}, log=lambda m: None)
    hub.set_core(5)
    class FakeDev:
        def __init__(self, roles): self.keys, self.buttons, self.roles, self.pad = set(), set(), roles, None
    kb = FakeDev(("kbd",))
    for code, val in ((30, 1), (30, 2), (30, 0), (58, 1), (58, 0), (104, 1), (104, 0)):
        hub._kbd_key(kb, code, val)
    q = hub.take_x16_keys()
    check(q == [31, 31, 31 | 0x80, 30, 30 | 0x80, 85, 85 | 0x80],
          "A press / repeat / release, Caps Lock, Page Up as key numbers %s" % q)
    check(not hub.caps and not hub.restore, "Caps Lock / Page Up not taken as MEGA65 CAPS / RESTORE")
    hub.kbd_keys = {29, 56}
    hub._kbd_key(kb, 111, 1)                     # Ctrl+Alt+Del: the daemon's reset, not a key
    check(hub.take_x16_keys() == [] and hub.actions, "Ctrl+Alt+Del stays a system action %s" % hub.actions)
    ms = FakeDev(("mouse",))
    hub.devs[99] = ms
    hub.x16_dx, hub.x16_dy = 300, -2
    ms.buttons.add(inp_mod.BTN_LEFT)
    pk = hub.take_x16_mouse()
    check(pk == X.mouse_packet(255, -2, 1) + X.mouse_packet(45, 0, 1) and hub.take_x16_mouse() == b"",
          "mouse: large move split into packets, button state, then quiet")
    hub.set_core(1)
    hub._kbd_key(kb, 30, 1)
    check(hub.take_x16_keys() == [], "core 1 again: no key numbers queued")

    if os.path.exists(os.path.join(d, "m65d.py")) and "x16_queue_chars" in open(os.path.join(d, "m65d.py")).read():
        print("6  m65d control commands on core 5 (type / key / keys -> IBM key numbers)")
        sys.modules.pop("m65d", None)
        m65d = importlib.import_module("m65d")
        dm = m65d.Daemon.__new__(m65d.Daemon)
        sent = []
        class FakeX16:
            def keys(self, codes, src="cmd"): sent.append(list(codes))
        dm.x16, dm.x16q, dm.x16_keys_down, dm.core = FakeX16(), [], set(), 5
        def drain():
            t = time.time() + 1e6
            dm.x16_run_keys(t)
            out = [c for f in sent for c in f]
            sent.clear()
            return out
        r = dm.command("type PRINT 6*7\\n")
        flat = drain()
        want = []
        for p in X.text_keys("PRINT 6*7\r"):
            want += p
        check(r.startswith("ok") and flat == want, "type 'PRINT 6*7\\n' -> the bench's key numbers (%s)" % r)
        dm.command('type DOS"$"')
        check(drain() == [c for p in X.text_keys('DOS"$"') for c in p], "type DOS\"$\" (Shift around \" and $)")
        dm.command("key RETURN")
        check(drain() == [43, 43 | 0x80], "key RETURN -> Enter press / release")
        dm.command("key UP 50")
        check(drain() == [83, 83 | 0x80], "key UP -> cursor up")
        kp = m65d.KEYPOS
        cols = [0] * 9
        for n in ("A", "LSHIFT"):
            c, r_ = kp[n]; cols[c] |= 1 << r_
        dm.command("keys " + " ".join("%x" % v for v in cols))
        d1 = drain()
        dm.command("keys 0 0 0 0 0 0 0 0 0")
        d2 = drain()
        check(d1 == [44, 31] and d2 == [31 | 0x80, 44 | 0x80],
              "keys: A + LSHIFT in one report -> Shift first on press, last on release (%s %s)" % (d1, d2))
        def mat(*names, ctrl=0):
            cols = [0] * 9
            for n in names:
                c, r_ = kp[n]; cols[c] |= 1 << r_
            dm.command("keys " + " ".join("%x" % v for v in cols) + (" %x" % ctrl if ctrl else ""))
            out = drain(); dm.command("keys 0 0 0 0 0 0 0 0 0"); drain(); return out
        check(mat("1", "LSHIFT") == [44, 2], "keys: 1 + LSHIFT -> 44 before 2 (!)")
        check(mat("RSHIFT", "DOWN", ctrl=0x10) == [83], "keys: viewer's cursor up (RSHIFT + DOWN + up bit) -> Up only")
        check(mat("RSHIFT", "RIGHT", ctrl=0x20) == [79], "keys: viewer's cursor left -> Left only")
        check(mat("RSHIFT", "INST") == [75], "keys: RSHIFT + INST -> Insert")
        check(mat("RSHIFT", "F1") == [113] and mat("RSHIFT", "F7") == [119], "keys: RSHIFT + F1 / F7 -> F2 / F8")
        check(mat("RUNSTOP") == [126], "keys: RUN/STOP -> Pause/Break (the X16's STOP)")
        dm.command("key RUNSTOP")
        check(drain() == [126, 126 | 0x80], "key RUNSTOP -> Pause/Break")
        dm.command("key 40/80")
        check(drain() == [125, 125 | 0x80], "key 40/80 -> Scroll Lock (the X16's 40/80 key)")
        r1 = dm.command("pckeys 42,30"); p1 = drain()
        r2 = dm.command("pckeys 42"); p2 = drain()
        dm.command("pckeys 30,42"); p3 = drain()
        dm.command("pckeys"); p4 = drain()
        check(r1 == "ok" and p1 == [44, 31] and p2 == [31 | 0x80] and p3 == [31] and p4 == [31 | 0x80, 44 | 0x80],
              "pckeys: held PC keys in press order -> modifiers first / last (%s %s %s %s)" % (p1, p2, p3, p4))
        dm.command("pckeys 30"); drain()
        dm.command("pckeys 31"); p5 = drain()
        check(p5 == [31 | 0x80, 32], "pckeys: a gone key is released before the new one is pressed (%s)" % p5)
        t0 = dm.x16_pc_repeat[1]
        dm.x16_pc_typematic(t0 - 0.01); early = drain()
        for i in range(4):
            dm.x16_pc_typematic(t0 + i / 30.0 + 0.001)
        rep = drain()
        check(early == [] and rep == [32, 32, 32, 32], "pckeys typematic: none before 0.5 s, then 30 per second (%s)" % rep)
        dm.command("pckeys"); drain()
        dm.x16_pc_typematic(t0 + 5); check(drain() == [], "pckeys typematic stops when the key is released")
        dm.command("pckeys 119"); pz = drain()
        dm.x16_pc_typematic(time.time() + 2.0); pr = drain()
        dm.command("pckeys"); drain()
        check(pz == [126] and pr == [], "pckeys Pause/Break: one STOP, no typematic (%s %s)" % (pz, pr))
        # x16prg NAME run: the upload into RAM (fake), then RUN / SYS typed
        upd = os.path.join(os.environ.get("TMPDIR_X16", HERE), "upload_t")
        os.makedirs(upd, exist_ok=True)
        open(os.path.join(upd, "B.PRG"), "wb").write(bytes([0x01, 0x08, 0, 0, 0]))
        open(os.path.join(upd, "M.PRG"), "wb").write(bytes([0x00, 0x10, 0x60]))
        loads = []
        class FX2:
            def status(self): return {"ver": 3}
            def load_prg(self, prg): loads.append(prg); return prg[0] | prg[1] << 8
            def keys(self, codes, src="cmd"): sent.append(list(codes))
        real_x16 = dm.x16; dm.x16 = FX2()
        if getattr(m65d, "m65x16card", None):
            m65d.m65x16card.UPLOAD = upd
        else:
            m65d.m65x16card = type("C", (), {"UPLOAD": upd})
        r1 = dm.command("x16prg B.PRG run"); t1 = drain()
        r2 = dm.command("x16prg M.PRG run"); t2 = drain()
        r3 = dm.command("x16prg ../x")
        want1 = [c for p in X.text_keys("RUN\r") for c in p]
        want2 = [c for p in X.text_keys("SYS 4096\r") for c in p]
        check(r1.startswith("ok x16prg B.PRG 3 bytes at $0801; started") and t1 == want1 and
              r2.startswith("ok x16prg M.PRG 1 bytes at $1000") and t2 == want2 and r3.startswith("err"),
              "x16prg NAME run: RUN for $0801, SYS 4096 for $1000; bad name refused (%s | %s | %s)" % (r1, r2, r3))
        if "x16peek" in open(os.path.join(d, "m65d.py")).read():
            m5 = Model(); m5.ver = 5; m5.waiting = False; m5.ram.update({0x037B: 0, 0x0400: 0xAB, 0x0401: 0xCD})
            dm.x16 = X.X16(Br(m5), "", log=lambda s: None)
            r1 = dm.command("x16peek $0400 2"); r2 = dm.command("x16state"); r3 = dm.command("x16peek zz")
            dm.x16.keys([75, 75 | 0x80], "usb")
            r4 = dm.command("x16keylog")
            import json as J
            kl = J.loads(r4[3:]) if r4.startswith("ok ") else []
            check(r1 == "ok x16peek $0400 2 abcd" and r2.startswith("ok x16state input") and r3.startswith("err"),
                  "x16peek $0400 2 / x16state / a bad address (%s | %s | %s)" % (r1, r2, r3))
            check([(e["key"], e["up"], e["src"]) for e in kl] == [(75, False, "usb"), (75, True, "usb")],
                  "x16keylog: Insert (75) press / release from usb (%s)" % r4[:80])
            m5.ver = 3
            check(dm.command("x16peek $0400").startswith("err") and "x16peek=0" in dm.command("caps"),
                  "interface version 3: x16peek err, caps x16peek=0")
            got = []
            real_card = m65d.m65x16card
            m65d.m65x16card = type("C", (), {"command": staticmethod(lambda card, rest, h, run: got.append(rest) or "ok"),
                                              "UPLOAD": upd})
            dm.x16_hold = lambda on: None
            dm.command("x16card get MY GAME.PRG")
            m65d.m65x16card = real_card
            check(got == ["get MY GAME.PRG"], "x16card: the rest of the line reaches m65x16card (%s)" % got)
        dm.x16 = real_x16
        dm.core = 1
        dm.x16q, dm.cols, dm.input_dirty = [], [0] * 9, False
        dm.command("keys 1 0 0 0 0 0 0 0 0")
        check(not drain() and dm.cols[0] == 1, "core 1: keys still set the MEGA65 matrix")

    if os.path.exists(os.path.join(d, "m65d.py")) and "x16_nv_preload" in open(os.path.join(d, "m65d.py")).read():
        print("7  board top 3: SNES pads, NVRAM preload / write-back, power-off / reset requests")
        inp_mod = sys.modules["m65input"]
        P0 = inp_mod.Pad
        _devnull = os.open(os.devnull, os.O_RDONLY)          # an fd the pad's ioctls fail on (no device)
        P = lambda fd, port, keys, absb: P0(_devnull, port, keys=keys, absb=absb)
        pad_a = P(-1, 2, keys=set(range(0x130, 0x13c)), absb=set())     # a gamepad (face buttons by position)
        pad_a.fire = {0x130, 0x136}; pad_a.keys = {inp_mod.BTN_START}; pad_a.hat = [0, -1]
        check(pad_a.snes() == (1 << 0) | (1 << 10) | (1 << 3) | (1 << 4),
              "gamepad: South = B, TL = L, Start, hat up (0x%03x)" % pad_a.snes())
        pad_c = P(-1, 1, keys=set(range(0x130, 0x13c)), absb=set())
        pad_c.fire = {0x131}; pad_c.keys = {inp_mod.BTN_SELECT}
        check(pad_c.snes() == (1 << 8) | (1 << 2), "gamepad: East = A, Select (0x%03x)" % pad_c.snes())
        pad_b = P(-1, 1, keys=set(range(0x120, 0x12c)), absb={0x02, 0x05})   # twin-stick "joystick" pad
        pad_b.fire = {0x120, 0x123}; pad_b.keys = set(); pad_b.hat = [1, 0]
        check(bool(pad_b.remap) and pad_b.snes() == (1 << 9) | (1 << 1) | (1 << 7),
              "twin-stick pad: 1 = X (top), 4 = Y (left), hat right (0x%03x)" % pad_b.snes())
        hub2 = inp_mod.InputHub({}, log=lambda m: None)
        class D2:
            def __init__(self, pad): self.pad, self.roles, self.keys, self.buttons = pad, ("pad",), set(), set()
        hub2.devs = {11: D2(pad_b), 10: D2(pad_a)}
        pres, words = hub2.x16_pads()
        check(pres == 3 and words[0] == pad_a.snes() and words[1] == pad_b.snes() and words[2:] == [0, 0],
              "x16_pads: pad 1 = the first pad connected, present mask 3")
        hub2.devs = {}
        check(hub2.x16_pads() == (0, [0, 0, 0, 0]), "no pad: present 0 (the KERNAL keeps its keyboard joystick)")

        sys.modules.pop("m65d", None)
        m65d = importlib.import_module("m65d")
        class FX:
            def __init__(self):
                self.flags, self.nv, self.log, self.ver = 0x08, bytes(64), [], 2
            def status(self, long=False):
                return {"core": 5, "magic": ord("X"), "flags": self.flags, "ver": self.ver}
            def is_x16(self, st): return st is not None
            def nvram(self): return self.nv
            def nv_clear(self): self.log.append("clear"); self.flags &= ~0x04
            def nv_write(self, data, addr=0): self.log.append(("write", bytes(data)))
            def rtc(self): self.log.append("rtc")
            def load_rom(self, hold, before_release=None):
                self.log.append("rom"); before_release and before_release(); self.flags = 0x08; return True
        work = os.environ.get("TMPDIR_X16", HERE)
        nvf = os.path.join(work, "nvram_test.bin")
        if os.path.exists(nvf): os.unlink(nvf)
        dm = m65d.Daemon.__new__(m65d.Daemon)
        fx = FX()
        dm.x16, dm.x16_retry, dm.x16_nv_path, dm.x16_nv_saved, dm.x16_nv_pending = fx, 0.0, nvf, None, None
        dm.x16_nv_written, dm.x16_nv_check, dm.x16_events, dm.x16_poweroff, dm.x16_pads_sent = 0.0, 0.0, None, "poweroff", None
        dm.x16_hold = lambda on: None
        offs = []
        dm.poweroff = lambda: offs.append(1)
        m65d.ntp_synced = lambda: True
        t = 1000.0
        open(nvf, "wb").write(bytes(range(64)))
        fx.flags = 0x30                                  # waiting for a ROM: load, preload, clear
        dm.x16_step(t)
        check(fx.log[:3] == ["rom", ("write", bytes(range(64))), "clear"], "core start: ROM, NVRAM preload from the file, dirty cleared (%s)" % fx.log[:3])
        writes = []
        real_write = dm.x16_nv_write
        dm.x16_nv_write = lambda data, now: (writes.append(now), real_write(data, now))
        dm.x16_step(t + 1)                               # baseline events, nothing dirty
        fx.nv = bytes(range(1, 65)); fx.flags = 0x0C
        dm.x16_step(t + 2)                               # the KERNAL writes its profile in a burst:
        fx.nv = bytes(range(2, 66)); fx.flags = 0x0C
        dm.x16_step(t + 3)                               # changed again 1 s later
        dm.x16_step(t + 4)                               # not quiet for 3 s yet: no write
        n_burst = len(writes)
        dm.x16_step(t + 7)                               # quiet: ONE write of the final content
        fx.nv = bytes(range(3, 67)); fx.flags = 0x0C
        dm.x16_step(t + 8)
        dm.x16_step(t + 12)                              # quiet, but < 10 s since the last write
        n_limit = len(writes)
        dm.x16_step(t + 17.5)
        check(n_burst == 0 and writes == [t + 7, t + 17.5] and n_limit == 1 and open(nvf, "rb").read() == bytes(range(3, 67)),
              "NVRAM write-back: one write after a burst (quiet 3 s), the next not before 10 s (%s)" % writes)
        fx.flags = 0x0C                                  # dirty but the same content: no write
        dm.x16_step(t + 30)
        dm.x16_step(t + 40)
        check(len(writes) == 2, "dirty with unchanged content: no write")
        fx.flags = 0x08 | 0x02                           # reset request toggled: logged only
        dm.x16_step(t + 31)
        check(not offs, "X16 reset request: no power-off")
        fx.flags = 0x08 | 0x02 | 0x01                    # power-off request toggled
        dm.x16_step(t + 32)
        check(offs == [1], "X16 power-off request -> the daemon's power-off (M65_X16_POWEROFF=poweroff)")
        dm.x16_poweroff = "ignore"
        fx.flags = 0x08 | 0x02
        dm.x16_step(t + 33)
        check(offs == [1], "M65_X16_POWEROFF=ignore: logged only")
        vids, focus = [], []
        dm.inp = type("I", (), {"linux_focus": True, "set_linux_focus": lambda self_, on: focus.append(on)})()
        dm.br = type("B", (), {"set_video": lambda self_, v: vids.append(v), "core_id": lambda self_: 5})()
        dm.kbdmap_close = lambda why: None
        r = m65d.Daemon.view(dm, "core")
        check(r == "ok view core" and vids == [0] and focus == [False],
              "view core: the core's own picture, keyboard to the core (%s %s %s)" % (r, vids, focus))
        os.unlink(nvf)

        print("8  core switch requests during a running switch are queued, never dropped")
        dm2 = m65d.Daemon.__new__(m65d.Daemon)
        cid = [5]; iprogs, mons = [], []
        dm2.br = type("B", (), {"core_id": lambda self_: cid[0], "iprog": lambda self_, a: iprogs.append(a)})()
        dm2.inp = type("I", (), {"linux_focus": False, "set_linux_focus": lambda self_, on: None})()
        os.environ["M65_SLOT1"] = "x16"
        dm2.kbdmap_close, dm2.lx_drop = (lambda why: None), (lambda why, flush=False: None)
        dm2.monitor = lambda cmd, wait=True: mons.append(cmd)
        r1 = dm2.switch_core("mega65")                 # X16 -> MEGA65: IPROG to slot 0
        r2 = dm2.switch_core("slot1")                  # 0.5 s later, the X16 still answers
        dm2.core_switch_step(5)                        # still the old core: nothing yet
        n_before = len(mons)
        cid[0] = 1; dm2.core_switch_step(1)            # the MEGA65 runs: the queued request goes out
        check(r1.startswith("ok switching to mega65") and r2.startswith("ok queued slot1") and iprogs == [0]
              and n_before == 0 and any("sffd36cf 42" in m for m in mons),
              "core slot1 during the switch to the MEGA65: queued, then applied (%s | %s | %s)" % (r1, r2, mons[-1:]))

print("TEST_M65X16 %s (%d failures)" % ("PASS" if not fails else "FAIL", fails))
sys.exit(1 if fails else 0)

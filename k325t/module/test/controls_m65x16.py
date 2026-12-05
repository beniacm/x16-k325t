#!/usr/bin/env python3
"""Failing controls for test_m65x16.py: each control copies the patched daemon files, injects one
defect and runs the test; every one must FAIL.
Usage: controls_m65x16.py <dir with the patched m65d.py m65input.py m65io.c m65x16.py> <work dir>"""
import os, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
TEST = os.path.join(HERE, "..", "test_m65x16.py")
CONTROLS = [
    ("SNES map: South and East swapped", "m65input.py", "SNES_GAMEPAD = {0x130: 0, 0x134: 1, 0x131: 8,",
     "SNES_GAMEPAD = {0x130: 8, 0x134: 1, 0x131: 0,"),
    ("pads in port order instead of arrival", "m65input.py", "pads = sorted(self.pads, key=lambda p: p.seq)[:4]",
     "pads = sorted(self.pads, key=lambda p: p.port)[:4]"),
    ("NVRAM write limit 0 s", "m65d.py", "    X16_NV_MIN_S = 10.0", "    X16_NV_MIN_S = 0.0"),
    ("NVRAM written even if unchanged", "m65d.py", "            elif data != self.x16_nv_saved:",
     "            elif True:"),
    ("power-off setting ignored", "m65d.py", '                if self.x16_poweroff == "poweroff":',
     "                if True:"),
    ("no NVRAM preload", "m65d.py", "            self.x16.nv_write(data)\n", "            pass\n"),
    ("key numbers: Enter wrong", "m65x16.py", "29: 0x14, 30: 0x1C", "29: 0x14, 30: 0x1B"),
    ("keys: codes sorted by number (modifier order lost)", "m65d.py",
     "        return d + [k | 0x80 for k in u]", "        return sorted(downs) + [k | 0x80 for k in sorted(ups)]"),
    ("keys: composite RSHIFT forms not decoded", "m65d.py", "        if rs in held:\n", "        if False:\n"),
    ("keys: RUN/STOP sent as Esc", "m65d.py", "            if pos == KEYPOS[\"RUNSTOP\"]:", "            if False:"),
    ("key RUNSTOP = Esc", "m65d.py", '"RUNSTOP": 126, "STOP": 126,', '"RUNSTOP": 110, "STOP": 110,'),
    ("NVRAM saved without a quiet period (two saves at start)", "m65d.py", "    X16_NV_QUIET_S = 3.0", "    X16_NV_QUIET_S = 0.0"),
    ("pckeys: new presses before the releases", "m65d.py", "        codes = [k | 0x80 for k in ups] + downs",
     "        codes = downs + [k | 0x80 for k in ups]"),
    ("pckeys: no typematic", "m65d.py", "            self.x16q.append((now, [rep[0]]))", "            pass"),
    ("x16prg: written without the halt", "m65x16.py", "        if not self.halt(True):\n", "        if False:\n"),
    ("peek: answer taken without the count / address echo", "m65x16.py",
     "            if r1 is not None and r1[154] == (c0 + 1) & 0xFF and (r1[152] << 8 | r1[153]) == a:",
     "            if r1 is not None:"),
    ("state: blnsw sense inverted", "m65x16.py", 'return ("input" if b == 0 else "running")',
     'return ("input" if b != 0 else "running")'),
    ("key log: nothing logged", "m65x16.py", '                self.keylog.append((t, c, src if ok else src + ",lost"))',
     "                pass"),
    ("x16card: words instead of the rest of the line", "m65d.py", "return m65x16card.command(card, rest,",
     "return m65x16card.command(card, a,"),
    ("x16prg: BASIC pointers not set", "m65x16.py", "            if la == BASIC_START:\n", "            if False:\n"),
    ("core switch requests during a switch accepted and dropped", "m65d.py",
     "        if sw and time.time() < sw[1]:\n", "        if False:\n"),
    ("Pause/Break repeats", "m65d.py", "    X16_NO_REPEAT = (126,)", "    X16_NO_REPEAT = ()"),
    ("view core missing", "m65d.py", '        if target == "core":', '        if target == "corex":'),
]


def main():
    src, work = sys.argv[1], sys.argv[2]
    bad = 0
    for name, f, a, b in CONTROLS:
        d = os.path.join(work, "control")
        shutil.rmtree(d, ignore_errors=True)
        os.makedirs(d)
        for g in ("m65d.py", "m65input.py", "m65io.c", "m65x16.py", "m65x16card.py"):
            if os.path.exists(os.path.join(src, g)):
                shutil.copy(os.path.join(src, g), d)
        s = open(os.path.join(d, f)).read()
        assert s.count(a) == 1, name
        open(os.path.join(d, f), "w").write(s.replace(a, b))
        env = dict(os.environ, TMPDIR_X16=d, PYTHONPATH="")
        # the test imports m65x16 from its own directory first: put the mutated one there too
        if f == "m65x16.py":
            tdir = os.path.join(d, "t")
            os.makedirs(tdir)
            shutil.copy(TEST, tdir)
            shutil.copy(os.path.join(d, "m65x16.py"), tdir)
            test = os.path.join(tdir, "test_m65x16.py")
        else:
            test = TEST
        r = subprocess.run([sys.executable, "-I", test, d], capture_output=True, text=True, env=env)
        detected = r.returncode != 0
        print("control %-42s %s" % ("'%s'" % name, "DETECTED" if detected else "NOT DETECTED"))
        bad += not detected
    shutil.rmtree(os.path.join(work, "control"), ignore_errors=True)
    print("CONTROLS %s" % ("ALL DETECTED" if not bad else "%d NOT DETECTED" % bad))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""x16cfg.py -- module-side test tool for the X16-compatible core's CONFIG command (builds with the
CPU816 and / or TURBO option).  Runs on the Radxa module next to m65d (like m65x16.py's CLI: one spidev
transfer per call, the daemons may keep running).

Bridge interface (core id 5, STATUS / CORE_PUT as in doc/bridge-x16.md):
  CORE_PUT sub-command 0x0B CONFIG, one byte:  b4 = CPU select (0 = 65C02, 1 = 65C816; taken at the NEXT
      machine reset, kept until the FPGA is configured again), b2:0 = CPU speed (0 = 8 MHz, 1 = 16, 2 = 24,
      3 = 32, 4 = 40 MHz, each at most the bitstream's maximum; in effect at the next completed CPU cycle;
      cleared by every machine reset).
  STATUS 140 = the last CONFIG byte as received;  STATUS 141 = in effect: b7 turbo option present,
      b6 CPU816 option present, b4 the 65C816 runs, b3 the step in effect is an OVERCLOCK (fails static timing,
      see the docs), b2:0 the speed in effect;  STATUS 142 = the CPU clock in effect in MHz.
  A build without these options counts 0x0B as an unknown frame (STATUS 71 "dropped" + 1) and reads 0 there.

usage (on the module):
  x16cfg.py status                 STATUS 140 / 141 decoded
  x16cfg.py cpu 02|816 [reset]     set the select (keeps the speed in effect); "reset": m65d's reset
                                   (m65ctl reset over TCP 4511) and wait for the machine to run again
  x16cfg.py speed 0..4             set the speed (keeps the select)
  x16cfg.py raw BYTE               send BYTE as it is
environment: M65_SPI (default 3.0), M65_SPI_HZ (default 10000000)
"""
import os, sys, time, socket

CMD_STATUS, CMD_CORE_PUT, X16_CORE_ID = 0x01, 0x90, 5


class Bridge:
    def __init__(self):
        import spidev
        bus, dev = (int(v) for v in os.environ.get("M65_SPI", "3.0").split("."))
        self.spi = spidev.SpiDev()
        self.spi.open(bus, dev)
        self.spi.mode = 0
        self.spi.max_speed_hz = int(os.environ.get("M65_SPI_HZ", "10000000"))

    def status(self):
        r = self.spi.xfer2([CMD_STATUS, 0] + [0] * 152)[2:]
        return r if bytes(r[0:2]) == b"Me" else None

    def put(self, payload, timeout=1.0):
        t0 = time.monotonic()
        while time.monotonic() - t0 < timeout:
            st = self.status()
            if st is not None and (st[61] & 15) > 0:
                self.spi.xfer2([CMD_CORE_PUT, len(payload) >> 8, len(payload) & 0xFF] + list(payload))
                return True
            time.sleep(0.001)
        return False


def decode(st):
    c, s = st[140], st[141]
    return ("core %d ver %d | STATUS 140 = %02x (last CONFIG: select %d, speed %d) | 141 = %02x: turbo option %s, "
            "CPU816 option %s, running %s, speed in effect %d (%d MHz%s)" % (
                st[52], st[65], c, (c >> 4) & 1, c & 7, s, "yes" if s & 0x80 else "no", "yes" if s & 0x40 else "no",
                "65C816" if s & 0x10 else "65C02", s & 7, st[142] or 8,
                ", OVERCLOCK: fails static timing, tested on one board at room temperature, no guarantee" if s & 0x08 else ""))


def m65ctl(line):
    with socket.create_connection(("127.0.0.1", 4511), timeout=5) as k:
        k.sendall((line + "\n").encode())
        return k.recv(4096).decode(errors="replace").strip()


def main(argv):
    br = Bridge()
    st = br.status()
    if st is None or st[52] != X16_CORE_ID or st[64] != ord("X"):
        print("not the X16 core (status %s)" % (None if st is None else "core %d" % st[52]))
        return 1
    if len(argv) < 2 or argv[1] == "status":
        print(decode(st))
        return 0
    cur = st[140]
    if argv[1] == "cpu" and len(argv) > 2:
        sel = {"02": 0, "65c02": 0, "816": 1, "65c816": 1}[argv[2].lower()]
        val = (sel << 4) | (st[141] & 0x07)       # keep the speed in effect (the echo may be older than a reset)
    elif argv[1] == "speed" and len(argv) > 2:
        val = (cur & 0x10) | (int(argv[2]) & 7)   # keep the requested select
    elif argv[1] == "raw" and len(argv) > 2:
        val = int(argv[2], 0) & 0xFF
    else:
        print(__doc__)
        return 2
    if not br.put([0x0B, val]):
        print("CORE_PUT: no free mailbox slot")
        return 1
    time.sleep(0.05)
    print("sent CONFIG %02x" % val)
    if argv[1] == "cpu" and len(argv) > 3 and argv[3] == "reset":
        print("m65d:", m65ctl("reset"))
        for _ in range(100):                       # machine running again (STATUS 60 b4 = in reset)
            time.sleep(0.05)
            s2 = br.status()
            if s2 is not None and not (s2[60] & 0x10):
                break
    print(decode(br.status()))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

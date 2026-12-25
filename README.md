# x16-k325t

An X16-compatible core for the QMTech XC7K325T core board ("K325T") on a CM4-format carrier with a
Radxa CM3 module.  The FPGA holds the machine: 65C02 at 8 MHz, VERA, YM2151, two VIAs, SMC and RTC
models, 256 KB ROM, 40 KB + 1 MB RAM, an SD card emulator.  The Linux module loads the ROM, serves
the SD card and feeds keyboard, mouse, pads and the clock.  Picture and sound go out over HDMI
(640x480, 48 kHz).  The module-side daemons and the core switching (MEGA65 in flash slot 0, this
core in slot 1) are in the harness repository, https://github.com/beniacm/mega65-k325t-cm4.

Not affiliated with the makers of the original machine; no logo of theirs is used.

## Known-good set

| part | version |
|---|---|
| this repository | tag `rig-2026-12-25` (previous known-good: `rig-2026-12-16`, without the VERA back-to-back fix) |
| harness, `rockchip/` daemons | https://github.com/beniacm/mega65-k325t-cm4 tag `rig-2026-12-12b` (the daemons need no change for the CPU / speed options) |
| MEGA65 core (flash slot 0) | https://github.com/beniacm/mega65-core-k325t-cm4 tag `rig-2026-12-25` (40.5 / 81 MHz clock switch, no module picture, fixes taken ahead of upstream) |
| ROM | release R49 of https://github.com/X16Community/x16-rom, `rom.bin` (256 KB), not included |
| bitstream (flash slot 1 on one board since 2026-12-25) | built from this repository (RTL of commit bcb9964) with `X16_CPU816=1 X16_TURBO=1 X16_TURBO_K=4` as in `doc/x16_board.md` ("Build"): 65C02 and 65C816 in one bitstream, CPU speed 8 / 16 / 24 / 32 MHz, all timing met; configuration data md5 c44b3761c5b60dae2bf8f772572cef76, .bit file md5 0c89fe60fde6f195872cf97b5be87b7c (not included; `rig-2026-12-16`: configuration data md5 2fb66f46745fe7ec916b6e05d452aa6f). It starts as the plain machine: 65C02 at 8 MHz. CPU and speed are set from the module with `k325t/tools/x16cfg.py` (doc/cpu816.md) |
| VERA back-to-back fix | in tag `rig-2026-12-25` and its bitstream, not in `rig-2026-12-16`: a 65C816 16-bit load / store to two VERA registers acted on the second one twice; fixed with upstream vera-module PR #41 (commit ceb7c08).  Tested in simulation and on one board at 8 to 32 MHz, each with the unfixed design failing; picture, sound and the whole Second Reality port on both CPUs checked against the `rig-2026-12-16` bitstream; tests repeated from flash slot 1 on 2026-12-25 (doc/vera_port.md, "Back-to-back accesses") |
| bitstream without options | the same source built without options is the earlier build "t4b": configuration data md5 d5f293f85196e603fff9ada848a8cd85 |
| bridge interface version | 6 (STATUS 65); capabilities byte STATUS 51 = 0x80 (no module picture) |
| daemon files (md5 prefixes, harness tag) | m65d.py 556aa3e7, m65io.c 7796b9d8, m65input.py 5639f084, m65kbdmap.py 9081578f, m65x16.py 9b59f857, m65x16card.py decb1927, x16/x16part.py a354bfd8 |

## Measured on the board (one K325T + Radxa CM3, December 2026)

- 47 programs from a curated card (games, demos, music players, tools, development tools), each with
  its own start command: 40 ran; 1 failed with the same BASIC error in the official emulator; 3 need a
  game pad pressed by hand and were not resolved; 2 started, their writing functions not tried; 1 had
  clipped sound, fixed since (0 full-scale samples on the current build).  Run on earlier builds.
- The BENCH program's jiffy times equal the 8 MHz emulator's within one jiffy; the jiffy clock runs at
  59.56 Hz (expected 59.524 Hz).
- Card: SAVE / LOAD, a 39,424-byte BSAVE + BVERIFY, MD / R / S / RD, intact after a reset and
  byte-identical on the Linux side.  A refused write gives `25,WRITE ERROR` and READY within about
  0.3 s; the card works again without a reset.
- Resets at READY, in programs, during a VERA-FX demo (5 times) and during 4 other titles: banner within
  0.75-1.8 s, the editor works, no sound left.
- 10 of 10 core switches from flash; X16 at READY 6.7-6.8 s after the switch.
- NVRAM save and preload, `x16prg`, NMI warm start, `x16peek` / `x16state`, `x16card` with blanks in
  names, the browser viewer's keyboard.
- Sound (current build, from flash): a YM2151 test tone's folded images -82 / -88 dB and a PSG tone's -63 dB
  re the tone (-17 / -23 and -19 dB on the earlier builds, which held the YM sample and interpolated linearly
  to 48 kHz); output peaks at most 29,204 (-1 dBFS), 0 full-scale samples, in a loud demo and a game
  intro that drives the limiter all the time.
- Banked RAM 1 MB (current build, from flash): the banner shows 1024K, MEMTOP reports 128 banks, a test
  writes and reads every byte of banks 0-127 with its own pattern (the 512 KB build fails this test), bank
  numbers 128-255 read as open bus like the emulator.
- The configuration flash's JEDEC ID read through this core: 01 60 18.
- A title that "needs a pad" may simply read pad 1 because a USB pad is connected: it then ignores the
  keyboard (Chase Vault); START on the pad starts it.

Not tested: pad buttons pressed by hand; the Insert key of a USB keyboard on the module.

## Not included

- The ROM: build or download `rom.bin` of R49 from https://github.com/X16Community/x16-rom.  On the
  module it goes to `/root/m65/x16/rom.bin`; the simulations take it from `X16B_ROM` / `ROM`.
- Bitstreams, SD card images, programs.

## Build, simulate, test

`doc/x16_board.md`: design, simulation, the build command and its expected figures, how the bitstream
gets to the board (JTAG, then flash slot 1 from the module), and the board
test.  `doc/bridge-x16.md`: the FPGA <-> module interface.

Quick check without the board (Verilator 5, GHDL 5, mtools, dosfstools):

```
sim/x16b/make_card.sh sim/out/card.img
sim/x16b/build.sh
X16B_ROM=<rom.bin> X16B_SD=sim/out/card.img X16B_FAST=1 sim/out/x16b/obj/Vx16_sys
```

## Module side

The daemons (`m65d`, `m65io`, `m65input`, `m65kbdmap`) and the X16 modules are installed from the
harness repository's `rockchip/`; those are the authoritative copies.  `k325t/module/` here holds the
X16 modules only for the offline tests (`k325t/module/test_m65x16.py`, `k325t/module/test/`), byte-
identical to harness 2e2e40b.  `k325t/module/test/test_m65io_window.py` builds the harness's `m65io.c`
against a fake bridge (`k325t/module/test/fake_bridge.c`).

## Layout

| path | content |
|---|---|
| `vera/` | VERA v48.0.1 + PR #41 ported to Xilinx 7-series |
| `cpu/kdyke65c02/` | the 65C02 |
| `cpu/p65c816/` | the 65C816 (build option `X16_CPU816`, doc/cpu816.md) |
| `sys/` | the machine; `sys/third_party/`: IKAOPM, VIA 6522 |
| `k325t/` | board top, bridge, SD emulator, HDMI, constraints, build scripts; `k325t/module/`: test copies of the X16 modules |
| `sim/` | benches |
| `doc/` | `x16_board.md`, `bridge-x16.md`, `vera_port.md`, `cpu-qualification.md`, `x16_card_partition.md`, `m1.md` (milestone 1: VERA alone), `m2.md` (milestone 2: the machine in simulation) |

## Licences

The repository as a whole: GPL-3.0 (`LICENSE`).  Our own files are GPL-3.0; the VIA (GPL-3.0) makes a
bitstream with the machine GPL-3.0.  Parts from other projects keep their licences:

| part | origin | licence |
|---|---|---|
| `vera/` | https://github.com/X16Community/vera-module v48.0.1 (`vera/UPSTREAM.md`) | MIT (`vera/LICENSE`), also for our changes there |
| `cpu/kdyke65c02/` | https://github.com/kdyke/65xx (`cpu/kdyke65c02/PROVENANCE.md`) | MIT (in each source file) |
| `cpu/p65c816/` (build option `X16_CPU816` only) | https://github.com/MiSTer-devel/SNES_MiSTer `rtl/65C816` (`cpu/p65c816/PROVENANCE.md`) | GPL-3.0 (`cpu/p65c816/LICENSE.SNES_MiSTer`) |
| `sys/third_party/ikaopm/` | https://github.com/ika-musume/IKAOPM | BSD-2-Clause (`sys/third_party/ikaopm/LICENSE`) |
| `sys/third_party/via6522/` | Gideon Zweijtzer, from https://github.com/MiSTer-devel/C64_MiSTer via https://github.com/MJoergen/C64MEGA65 (`sys/third_party/PROVENANCE.md`) | GPL-3.0 (file header) |
| `k325t/vhdl/`, `k325t/rtl/bt656_video.v`, `k325t/rtl/linux_fb_x16.v` | https://github.com/beniacm/mega65-core-k325t-cm4, fork of https://github.com/MEGA65/mega65-core (`k325t/vhdl/SOURCES.md`) | LGPL-3.0 (`k325t/vhdl/LICENSE-mega65-core.txt`); the HDMI files LGPL-3.0-or-later |
| key table in `k325t/module/m65x16.py` | https://github.com/X16Community/x16-smc (`ps2.h`) | BSD-2-Clause (`LICENSES/x16-smc-BSD-2-Clause.txt`) |

The SMC / RTC / I2C models and the output limiter are written after the official emulator
(https://github.com/X16Community/x16-emulator, BSD-2-Clause); no code is copied.

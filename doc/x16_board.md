# The X16-compatible machine on the K325T board

## Design

`k325t/rtl/k325t_x16_top.v` = `k325t/rtl/x16_board.v` + MMCMs + HDMI encoder / serialisers + ICAPE2
(warm boot into another flash slot).  `x16_board.v` holds the machine (`sys/x16_sys.v`), the bridge to
the Linux module, the SD card emulator, the CORE_PUT mailbox, the 48 kHz audio path, the low-RAM copy
for the peek and the module's picture.

| block | source | notes |
|---|---|---|
| 65C02 | `cpu/kdyke65c02/` | 8 MHz, a clock enable of clk16; chosen in `doc/cpu-qualification.md`; changes in `cpu/kdyke65c02/CHANGES.md` |
| VERA | `vera/` | v48.0.1 ported to 7-series (`doc/vera_port.md`) |
| YM2151 | `sys/third_party/ikaopm/` | 3.579545 MHz phase-accumulator enable |
| VIA 6522 x 2 | `sys/third_party/via6522/` | |
| SMC, RTC (MCP7940N, 64 B SRAM), I2C | `sys/x16_smc.v`, `sys/x16_rtc.v`, `sys/x16_i2c_slave.v` | register models; keys, mouse, pads, time and the saved SRAM come from the module |
| memory, decode, wait states, audio mix | `sys/x16_sys.v`, `sys/x16_audio_mix.v` | 256 KB ROM (16 banks, loaded by the module), 40 KB low RAM, 512 KB banked RAM |
| SD card | `k325t/vhdl/sd_emu.vhdl` | SPI-mode SDHC emulator on VERA's SPI pins; the module serves the sectors |
| bridge | `k325t/vhdl/rk_bridge.vhdl`, `k325t/rtl/rk_bridge_x16.vhdl` | SPI link to the module (`doc/bridge-x16.md`) |
| mailbox | `k325t/rtl/x16_mailbox.v` | CORE_PUT frames into ROM, keys, mouse, RTC, pads, NVRAM, RAM, halt, peek |
| audio out | `k325t/rtl/x16_limiter.v`, `k325t/rtl/audio_48k.v` | the emulator's output limiter (-1 dBFS ceiling), resampled to 48 kHz for HDMI |
| module's picture | `k325t/rtl/linux_fb_x16.v`, `k325t/rtl/bt656_video.v` | 720x576 BT.656 input, the centre 640x480 shown in VERA's frame on request |

Clocks:

| clock | frequency | used by |
|---|---|---|
| clk16 | 16.000 MHz | CPU (8 MHz as a clock enable), RAM, ROM, VIAs, YM, SMC / RTC, mailbox parser |
| clk25 | 25.000 MHz | VERA, pixel clock (640x480 at 59.524 Hz), audio, HDMI encoder |
| clk250 | 250 MHz | TMDS serialiser (fabric 10:1) |
| clk100 | 100 MHz | SD emulator (8 x VERA's 12.5 MHz SCLK), bridge SD / control side |
| clkbr | 162.5 MHz (second MMCM) | bridge SPI front end |

Crossings and constraints: `k325t/xdc/k325t_x16_radxacm3.xdc` (pins for the Radxa CM3 carrier, HDMI on
J11 through a Sipeed DVI Pmod).

Machine reset (bridge INPUT ctrl b0, SW3, an SMC reset request, and the wait for the ROM after
configuration), compared with x16-emulator r49's `machine_reset`:

| block | x16-emulator | this core |
|---|---|---|
| 65C02, RAM / ROM bank latches | reset | reset |
| VIA1, VIA2 | reset | reset |
| VERA registers, FX, layers, composer, sprite engine, SPI | reset | reset |
| VERA PSG voices, PCM | reset | reset |
| VERA video timing | - | keeps running (the HDMI sink stays locked) |
| VRAM | kept | kept |
| palette, sprite attributes | reset | kept (the KERNAL rewrites both) |
| YM2151 | not reset (the KERNAL's audio init silences it) | reset |
| SMC keyboard / mouse buffers | flushed | kept |
| RTC time and SRAM | kept | kept |
| SD card | not reset (the KERNAL sends CMD0) | a pending request is dropped |

Tests that guard it: `sim/x16b` mode `X16B_VRESET=1` (a reset out of a VERA FX state: READY, a typed
line executes, VRAM writes work, silence) and the board test below.

Block RAM: 378 of 445 RAMB36 tiles.  The banked RAM is 512 KB (`RAM_BANKS` = 64): with the module's
picture buffer (104 RAMB36) a larger RAM does not fit.

## Bridge interface

`doc/bridge-x16.md`: frames, CORE_PUT sub-commands, STATUS bytes, refused writes (SD_WNAK), RAM peek,
reset.  Interface version (STATUS 65): 5.

## Simulation

Verilator 5.054, GHDL 5.0.1 (the VHDL parts are converted to Verilog), g++, python3, mtools and
dosfstools.

```
sim/x16b/make_card.sh sim/out/card.img
sim/x16b/build.sh
X16B_ROM=<rom.bin> X16B_SD=sim/out/card.img X16B_FAST=1 sim/out/x16b/obj/Vx16_sys
```

The bench plays the Linux module over the real SPI bridge: it loads the ROM in CORE_PUT frames, serves
the SD emulator's sectors from the card image, and types through KEYS frames.  It ends with
`X16B SIM PASS (0 failures)`.

| mode (environment) | checks |
|---|---|
| default | boot, `PRINT 6*7`, `DOS"$"`, SAVE / LOAD / LIST, BSAVE of 39,680 bytes + BVERIFY, MD / R / S, all again after a reset, then the `X16B_FAST` steps |
| `X16B_FAST=1` | boot, `DOS"$"`, reset during a program, NVRAM, pads, x16prg, NMI, the module's picture (23 checks) |
| `X16B_NAK_ONLY=1` | refused writes: a data block and a last write refused, error and READY within about a second, card usable without a reset |
| `X16B_PEEK=1` | RAM peek: CPU and RAM_WRITE writes visible, no halt, live values |
| `X16B_VRESET=1` | reset out of a VERA FX state |

`X16B_SD_FILE` names a file in the card's root (default `HELLO.PRG`, which `make_card.sh` writes).
The ROM is not included.

Other benches: `sim/sys/` (the machine alone with an SD card model), `sim/cpu/` (65C02 qualification),
`sim/vdiff/` (VERA port against the unmodified upstream RTL), `sim/limiter/` (the output limiter
against the emulator's algorithm), `sim/m1/` (milestone 1, `doc/m1.md`).

## Build

Vivado 2025.2.1, non-project Tcl flow, from the repository root:

```
TCL=build_x16.tcl X16_IMPL=explore X16_PLACE=ExtraNetDelay_high k325t/build.sh x16_k325t_radxacm3
```

- `VIVADO` = path of the vivado binary (default `~/Xilinx/2025.2.1/Vivado/bin/vivado`);
  `VIVADO_THREADS` (default 4).  The script waits while the 1-minute load average is 13 or more or
  6 or more Vivado processes run, then builds at nice 19.
- Result: `build/bit/x16_k325t_radxacm3.bit` plus the reports (`_util.rpt`, `_timing.rpt`, ...) and
  the Vivado log next to it (`BITDIR` moves them).  About 10 minutes.
- Expected result (the build in flash on the test board, rebuilt from a fresh clone of this
  repository): 8,621 LUTs, 8,779 registers, 378 / 445 RAMB36 tiles, 0 critical warnings, all timing
  met: clkbr +0.226 ns, clk100 +5.389 ns, clk16 +44.443 ns, clk25 +29.298 ns, clk250 +1.570 ns, hold
  +0.039 ns.  The `.bit` file is 4,776,578 bytes; its configuration data (the 'e' field, 4,776,436
  bytes) has md5 `d133fe5b9054024f4dd4d0c0528ff99b`, identical in both builds (only the header's
  date and time differ).  Another Vivado version or thread count may place differently; with these
  sources the bridge clock's margin was +0.02 to +0.23 ns over six placer directives.

To the board (tools of the harness repository):
1. JTAG first: `scripts/program.sh build/bit/x16_k325t_radxacm3.bit` (into SRAM; lost at power-off).
2. Flash slot 1, once the board test passes: copy the bitstream to the module and write it with
   `rockchip/m65flash.py write 1 <file>` **while the MEGA65 core runs** (this core has no
   configuration-flash access: the flash id reads ff ff ff through it); set `M65_SLOT1=x16` in
   `/root/m65/m65d.env`.  `m65ctl core slot1` (or Ctrl+Alt+F2) switches to the X16.

## Board test (current build)

On the module: the harness daemons, the ROM at `/root/m65/x16/rom.bin`, the X16 card as partition 3
of the MEGA65's card (`doc/x16_card_partition.md`).  Picture and sound through the harness viewer or a
monitor.

1. Basics: READY, `PRINT 6*7` -> 42, `DOS"$"`; `m65ctl reset` at READY and inside a FOR loop -> banner
   within about 1 s.
2. Card: MD / CD, SAVE / LOAD / RUN; BSAVE of 39,424 bytes + BVERIFY, R / S / RD; again after a reset;
   the files byte-identical on the Linux side; fsck of the X16 FAT clean.
3. Refused write: `blockdev --setro <card device>` on the module, `SAVE"T1.PRG"` -> `25,WRITE ERROR`
   and READY within about a second, m65io logs "SD_WNAK sent"; `blockdev --setrw`, `DOS"$"` and a SAVE
   work without a reset; `DOS"S:T1.PRG"`.
4. Resets out of a demo that uses VERA FX (Second Reality X16, 60 s or more after RUN), 5 times, and
   out of titles with bitmap / tiles / sprites: banner, `PRINT 6*7` -> 42, `POKE 1100,42` then
   `x16peek 044c` -> 2a, no sound left.  With `view linux` shown, a reset does not disturb that picture.
5. `x16state` at READY -> `input`, in a running loop -> `running`; `x16peek` while the loop counts
   (values change, the CPU is not halted).
6. `x16card mkdir` / `put` / `ls` / `get` / `rm` with a name containing blanks.
7. NVRAM: change a profile setting -> one "X16 NVRAM saved" line in m65d's log; after a core switch
   away and back the setting is there.
8. `x16prg HELLO.PRG run` (BASIC) and a machine-language PRG (SYS); NMI (`m65ctl restore 1` /
   `restore 0`) -> warm start, program kept.
9. Sound: 0 full-scale samples over several minutes of a loud demo.
10. Core switches MEGA65 <-> X16, 10 times: X16 at READY each time.

## Known limits

- 512 KB banked RAM (block RAM budget with the module's picture).
- No configuration-flash access through the X16 core.
- A refused card write that is the last write of a DOS operation is reported by the next command that
  touches the card (`doc/bridge-x16.md`).
- VRAM keeps its contents across a reset (the emulator randomises it).
- Not tested on the board: pad buttons pressed by hand; the Insert key of a USB keyboard on the module.

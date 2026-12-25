# VERA v48.0.1 on Xilinx 7-series: port and differential proof

Upstream: X16Community/vera-module v48.0.1, commit `6e8bea68a5a0` (MIT, Frank van den Hoef), plus pull request #41
(commit `ceb7c08`, its direct child); see `vera/UPSTREAM.md`.  Every port change is listed below; `sim/vdiff` compares the
port with the unmodified upstream RTL.  Figures below are from the comparison with v48.0.1 unless a row says otherwise.

## What changed (and why)

| file | upstream | port |
|---|---|---|
| `main_ram.v` | 4 x iCE40 `SP256K` (16K x 16 SPRAM, nibble write mask) = 128 KB VRAM, 2 x 16K x 32 | 8 inferred lanes of 32K x 4 bit, one per write nibble, registered read (same 1-clock latency), read-first; `bus_addr[14]` is the top address bit instead of an SPRAM pair select |
| `mult_accum.v` | `pmi_dsp` (iCE40 MAC16): signed 16x16, 32-bit accumulator, OLOAD/OHOLD/ORST | plain signed multiply (DSP48E1) + 32-bit accumulator in fabric; ORST (asynchronous in MAC16) modelled as "reads 0 while `reset_accum`" + synchronous clear, cycle-equivalent because `reset_accum` is a register output |
| `video/video_modulator_mult_u8xu8_pair.v` | `pmi_dsp` in 8x8 mode (composite encoder only) | two unsigned 8x8 multiplies |
| `palette_ram.v` (new) | Lattice Radiant IP (256 x 16 EBR, byte enables, noreg, init `INIT_VALUE_00..0F`) | generic dual-port RAM, byte enables, 1-clock read, power-up contents = `palette_ram.mem` (checked equal to the IP's INIT_VALUE strings, all 256 entries) |
| `sprite_ram.v` (new) | Lattice Radiant IP (256 x 32 EBR, byte enables, noreg, all zero) | generic dual-port RAM, byte enables, 1-clock read, zero |
| `top.v` | module `top`; `inout extbus_d`; registers clocked by the bus strobes; iCE40 `WARMBOOT` on CTRL bit 7 | module `vera_top`; CPU bus from `vera_cpu_port` (strobe levels + held address/data, see "Bus capture"); CTRL bit 7 restarts VERA's power-on reset (parameter `RECONFIG_RESET`, default 1) and is reported on `fpga_reconfigure`; the access address is copied when the access starts (upstream PR #41, see "Back-to-back accesses"); extra outputs `hdmi_*` (VGA timing generator with active-high syncs and DE) and `audio_sample_*` (the DAC samples); `ext_reset`: the machine reset restarts a second power-on counter for everything except the VGA / composite timing generators (see "Machine reset") |
| `audio/psg.v` | - | the 16 voices' attributes are cleared on every reset |
| `vera_cpu_port.v` (new) | - | the CPU-side capture registers (see "Bus capture") |
| `video/video_vga.v`, `audio/audio.v` | - | `vga_de` output; latched DAC samples + strobe (for HDMI) |
| `graphics/sprite_line_buffer.v` | `wr_data_1` / `wr_data_2` assigned twice (identical) | duplicates removed (a multi-driven net for Vivado) |
| `dpram.v` | zero init only under Icarus | zero init always (= FPGA power-up) |
| `video/video_vga.v` | Icarus runs start the counters at 750/523 | always 0/0 (hardware) |
| `vram_if.v`, `addr_data.v` | combinational blocks that leave a variable unassigned on some paths | defaults added (no latches); the variables are only read on the paths that assign them |
| `graphics/composer.v` | `always @(posedge clk) display_active = ...` (blocking) | non-blocking; see "Simulation race R1" |

No vendor primitive remains in `vera/rtl` (no `SB_*`, `SP256K`, `pmi_*`, `PDP*`, `WARMBOOT`).

### Bus capture (milestone 1)
Upstream clocks `rdaddr_r` / `wraddr_r` with the rising edge of the read / write strobe and
`wrdata_r` with the falling edge of the write strobe.  `vera_cpu_port` does the same in the CPU's
clock domain (16 MHz = two clocks per 8 MHz CPU cycle): at the clock edge into PHI2 high it raises
the strobe level and captures the address; at the edge that ends the cycle it drops the strobe,
captures the write data, and latches the read data for the CPU.  `vera_top` keeps upstream's
3-flip-flop synchroniser of the strobe levels and acts on their falling edge.  No register is
clocked by a bus signal any more.  In the differential test the port's 16 MHz edges sit at the
reference's strobe edges (+124 / +249 x 0.5 ns into the cycle, against +125 / +249): the strict
per-clock comparison still passes at both CPU phases (`sim/vdiff/port_wrap.v`), so the CPU-visible
behaviour (read data per cycle, IRQ, video, audio, SPI) is unchanged.

### Back-to-back accesses (upstream PR #41)
Up to tag `rig-2026-12-16` (upstream v48.0.1) VERA acts on an access 2-3 clk25 after its strobe falls, with the
address register of the last strobe of that kind.  When the next CPU cycle is another read (or another write), that
register already holds the next address: both halves of a 65C816 16-bit load or store act on the second register.
`STA $9F20` with a 16-bit accumulator leaves ADDR_L alone and ends with the high byte in ADDR_M, `STA $9F23` writes both bytes to
DATA1, `LDA $9F23` steps DATA1 twice, and a store to $9F24 / $9F25 puts the first byte into CTRL (bit 7: VERA
resets).  The byte a load returns is right.  A 65C02 never makes two consecutive reads, or two consecutive writes, of
different VERA registers, so its programs do not see this.  It was first seen here in the differential test
with `RECONFIG_RESET=1` (scripts fx_line, fuzz1-4).

Fix: upstream issue #37, pull request #41 (https://github.com/X16Community/vera-module/pull/41, commit ceb7c08 by Yazwh0),
taken into `vera/rtl/top.v`: VERA copies the address when it sees the access start (`rdaddr_seen_r`,
`wraddr_seen_r`) and handles the access with the copy.

Margin: the copy is taken 80-120 ns, plus the delay of the strobe's path to the synchroniser, after the strobe rises;
the next access changes the address 125 ns after it.  At every CPU speed (8-32 MHz) VERA gets 8 MHz bus cycles, so 125 ns is
the shortest distance.  The strobe path therefore has to stay below 5 ns; `k325t_x16_radxacm3.xdc` limits it to 4 ns
(routed: 1.45 ns at most).

| test | with the fix | without (control) |
|---|---|---|
| `sim/vdiff` against upstream ceb7c08, 21 scripts, phases 3 and 7, random X (2 seeds) | PASS | script `b2b816` fails (20,817 mismatching clocks) |
| the same, `RECONFIG_RESET=1`: fx_line, fuzz1-4 | PASS | all five fail |
| `b2b816` at 79 CPU / clk25 phases, 0.5 ns apart | PASS | - |
| `sim/b2b` (the machine, `b2btest.s`), 65C816, 8 / 16 / 24 / 32 MHz | 0 errors in all 11 tests, 16 passes each | every 16-bit test (3-10) counts errors, tests 0-2 none |
| the same, 65C02 (8-bit tests only) | 0 errors | the same |

Against v48.0.1 as the reference, the port now differs in vram_incr, fx_cache, fx_line, fx_affine, fuzz1-4 and b2b816: the
scripts whose consecutive cycles hit different registers and show the difference.

`sim/b2b/b2btest.s` is also the board test: `x16prg` it, read the result block with `x16peek 0400 64` (the format is in the
source).  Run on 2026-12-24 on one K325T + Radxa CM3, both bitstreams with the options `X16_CPU816=1 X16_TURBO=1
X16_TURBO_K=4`, at 8 / 16 / 24 / 32 MHz:

| board test | with the fix (loaded over JTAG) | tag `rig-2026-12-16` from flash slot 1 (control) |
|---|---|---|
| 65C816 | 1024 passes at each speed: 0 errors in all 11 tests | 16 passes at each speed: tests 3-10 count 16, 1072, 2048, 16, 16, 16, 48, 16 errors (as in simulation), tests 0-2 none |
| 65C816, 65,535 passes at 8 and at 32 MHz | 0 errors (201 s and 61 s) | - |
| 65C02, 1024 passes at each speed (tests 0-2) | 0 errors | 0 errors |

Also with the fix: boot, `n816test.s`, the ROM's CPU report on both CPUs, DOS"$", a LOAD of 12,490 bytes compared with the
file, a reset back to 8 MHz; the first 150 s of the Second Reality port load the same data at the same 10 s marks as the
control.  These results were read from RAM.

Picture and sound (HDMI capture, 2026-12-25, same board and bitstreams, tag `rig-2026-12-16` as the reference):

| check | with the fix (loaded over JTAG) | tag `rig-2026-12-16` from flash slot 1 |
|---|---|---|
| boot screen, 640x480 capture | 6 of 6 frames equal a reference frame | - (after a `PRINT` 749 pixels differ) |
| `b2btest.s` on the screen, 65C816, 8 and 32 MHz | B2BTEST PASS | B2BTEST FAIL |
| `PSGNOTE 0,$4A` | 440.04 Hz, -18.2 dBFS | 440.05 Hz, -18.2 dBFS |
| `FMNOTE 0,$4A` | 439.88 Hz, -23.7 dBFS | 439.87 Hz, -23.6 dBFS |
| Second Reality port, RUN to READY, 8 MHz | 65C02 817.0 s, 65C816 817.4 s; end screen as on 2026-12-16 | 65C02 817.3 s |

The demo's scenes were compared by eye, one frame at each change of its data offset (55 pairs on the 65C02, 57 on the
65C816): same scenes; the reference for both is the 65C02 run.
Sound inside the demo was not compared.  Its data offsets came in the same order at the same times on the
65C816.  On the 65C02 the first comparison did not match, because the poll paused about 5 s for each frame; repeated
with a poll every 0.3 s to +420 s, all 24 offsets held for 1 s or longer agree in order and within 0.22 s.

Since 2026-12-25 flash slot 1 of this board holds the bitstream with the fix (tag `rig-2026-12-25`, configuration data md5
c44b3761c5b60dae2bf8f772572cef76).  Started from flash: `b2btest.s` 1024 passes at 8 / 16 / 24 / 32 MHz on each CPU,
0 errors and PASS on the screen; `n816test.s` and the ROM's CPU report on both CPUs; reset from 32 to 8 MHz; DOS"$"; the
LOAD of 12,490 bytes without a difference; `PSGNOTE 0,$4A` 440.03 Hz, -18.2 dBFS.  There is no unfixed control for these
runs: the older bitstream is no longer in flash.

### Simulation race R1 (upstream `composer.v` line 136)
`display_active` is assigned with `=` inside a clocked block and read by the combinational
`display_data`, which the palette RAM samples on the same clock edge.  Synthesis makes it a
flip-flop either way (non-blocking semantics), but a simulator may let the palette see the new
value (one pixel per line differed between two builds with different evaluation order).  Both the port
and the reference build use the non-blocking form; the reference gets it from a copy that
`sim/vdiff/build.sh` writes to `sim/out/ref_fix/composer.v` (one line changed, checked by the
script).  The upstream checkout itself is never modified.  Verilator `-Wall` reports no other
BLKSEQ in the design.

### Read during write (SPRAM output in a write cycle)
The yosys `SB_SPRAM256KA` model drives X on DATAOUT in a write cycle; what the real SPRAM drives
is not documented.  The port returns the old word.  The comparison passed with the reference's X
resolved to 0 and to two different random values (`XASSIGN=unique`, seeds 1 and 2), so VERA never
uses the RAM output of a write cycle in anything the scripts reach.

## How the reference is simulated
The unmodified upstream RTL (plus R1) with its iCE40 primitives mapped onto the independent yosys
iCE40 simulation models (`sim/ref/ice40_prims.v`): `SP256K` -> `SB_SPRAM256KA`, `pmi_dsp` ->
`SB_MAC16` (VERA's parameters, others at MAC16 defaults), `PDP4K` -> `SB_RAM40_4K` (the Radiant
palette/sprite IP RTL is used as generated; its INITVAL strings are converted), `WARMBOOT` -> empty.
`PDP16K` (only in the IP's unused Nexus branch) is an empty stub.  The models are copied out of
the installed yosys by `sim/ref/extract_ice40_models.py`.
Assumption: Radiant's `pmi_dsp` defaults equal the MAC16 defaults (no input/pipeline registers);
VERA sets every parameter it relies on explicitly.

## The comparison (`sim/vdiff`)
Both models (Verilator 5.054, `--x-initial 0` = FPGA power-up zero) in one binary, driven by the
same 8 MHz bus master: each CPU cycle is 125 ns, address/CS valid early, RD or WR strobe during
PHI2-high (62.5 ns), the CPU latches read data at the end of PHI2; CPU phase chosen so no edge
coincides with a 25 MHz clock edge (runs at phase 3 and phase 7 x 0.5 ns).  Each model has its
own SPI slave (identical deterministic responder).  Compared on **every** 25 MHz rising edge:
vga_r/g/b, hsync, vsync, irq_n, spi_sck, spi_mosi, spi_ssel_n, audio lrck/bck/data (so every I2S
sample bit), data-bus output enable and data; plus the byte the CPU latches on every read.
Scripts are fixed bus-cycle sequences (no feedback from the models).

| script | what it drives | 25 MHz clocks | activity seen (reference) |
|---|---|---|---|
| power_on | nothing (power-up state) | 848,000 | - |
| default_palette | 320x240 8 bpp bitmap at 2x, border, sprites on with all-zero attributes, no palette writes | 1,688,000 | 228 colours (all 256 power-up entries shown) |
| regs_version | every address under DCSEL 0-6 and 63, DC_VER0-3 for all 64 DCSELs, write/read-back of layer, display, IRQ line, rate, ADDR regs | 140,000 | 948 reads, 203 distinct values |
| vram_incr | both ports x 16 increments x INCR/DECR, wrap at 0/$1FFFF, 65C02 RMW sequences (read, read, write back to back), 200 back-to-back cycles, nibble increment/address in 4-bit mode | 210,000 | 1,618 reads, 234 distinct |
| layers | random VRAM + palette; 64 raster bands: each layer x tile/bitmap x 1/2/4/8 bpp x 4 variants (tile 8/16 w/h, map sizes, T256C, scroll), H/V scale, border | 5,056,000 | 252 colours |
| window_modes | active window (DCSEL 1) and border per band, scale extremes (1..255), output modes 0/1/2/3, chroma disable, 240p, interlace IRQ/scanline reads | 8,820,000 | 1,530 colour codes (incl. composite), 11 IRQs |
| sprites | 128 sprites x 5 frames: 4/8 bpp, all sizes, flips, z, palette offsets, collision masks, 40-sprite pile-up on few lines; SPRCOL + VSYNC IRQ, ISR reads/clears | 3,360,000 | 252 colours, 10 distinct ISR values |
| irq_scanline | line IRQ at 0,1,2,255,256,257,479,480,481,511,520,524 (bit 8 via IEN), ISR clears, dense SCANLINE/IEN bit-6 reads, enable toggling | 5,700,312 | 34 IRQ edges, 250 distinct reads |
| psg | 16 voices, all 4 waveforms, widths, volumes, L/R, random rewrites | 1,260,000 | 35,184 I2S data toggles |
| pcm | 8 formats/volumes (8/16 bit, mono/stereo), rates 128/64/127/1/32/200(invalid), FIFO reset, fill past full, FULL/EMPTY reads, drain below 1/4 (AFLOW IRQ), refills | 4,780,634 | 9 AFLOW IRQs, 88,902 I2S toggles |
| spi | slow mode (CS high and low), BUSY polling, fast mode, auto-TX at the KERNAL's 9-cycle spacing and faster (overlapping), auto-TX in slow mode | 33,790 | 668 bytes, 256 distinct reads |
| fx_cache | 20 FX_CTRL settings: cache fill 8/4-bit, cache write, transparent writes, one-byte cycling, 16-bit hop, byte/nibble index, DCSEL 6 cache writes | 79,668 | 1,283 reads |
| fx_mult | multiplier on/off, accumulate (DCSEL 6 read), reset (read + FX_MULT bit 7), add/subtract, 32-bit result writes, read back | 39,284 | 239 distinct reads |
| fx_line | line helper, 4-bit, transparency, X/Y increments incl. x32, overflow reset | 32,865 | 810 reads |
| fx_poly | polygon filler, 2-bit polygon pixels and poke, 4-bit, cache writes, fill length reads (DCSEL 5) | 61,884 | 1,440 reads |
| fx_affine | affine helper, map sizes 2/8/32/128, clip, tile/map bases, cache fill/write, positions inside and outside the map | 256,456 | 254 distinct reads |
| b2b816 | 65C816 16-bit loads / stores / INC: address, data, DATA1 + CTRL, ADDR_H + DATA0, scroll pairs, 1,500 random pairs (needs the reference at ceb7c08) | 56,962 | 3,524 reads, 256 distinct |
| fuzz1-4 | random register traffic over every address and DCSEL (CTRL bit 7 excluded), all IRQs enabled, random VRAM/palette/sprites | 4 x ~879,600 | 15-22 IRQs, SPI and audio activity |

Total per run: 35,885,301 compared clocks (85.4 frames of 420,000 clocks), 20 scripts.

Results: **all 20 scripts PASS** at CPU phase 3 and at phase 7, with X resolved to 0,
and with randomised X (two seeds).  Port line coverage over all scripts (Verilator
`--coverage-line`): **3,228 of 3,235 lines = 99.8 %**; every file 100 % except
`video/video_modulator.v` 23 of 30 lines (composite encoder: the "active without colour burst"
case, lines 98-101, and the luma clamps, lines 133-136).

### Failing controls (`sim/vdiff/control.sh`)
The port is copied to `sim/out/defect_<kind>/`, one line changed, rebuilt, and must fail:

| defect | line | detected by |
|---|---|---|
| ram | VRAM nibble lane 3 takes lane 2's write enable | vram_incr (56 mismatching clocks, first: DATA0 read $C0 vs $00), fx_cache (21); `layers` passes: byte writes enable both nibbles of a byte, only nibble writes expose it |
| dsp | accumulator adds where it should subtract | fx_mult (1,273 clocks, first: DATA0 read $75 vs $8B) |
| palette | palette read address bit 0 stuck at 0 | default_palette (415,298 clocks; an earlier run: layers 1,502,688) |
| sample | the CPU-side read sample (`rd_sample`, what the CPU uses) taken on write cycles only | 16 of 20 scripts, only through the sampled-read check (VERA's own read mux stays right) |

Sampled-read check (the system's read-data scheme, `VERA_BUS = 1` in `sys/x16_sys.v`: the CPU takes
the read data only from `vera_cpu_port.rddata_q`, the ASYNC_REG sample at the end of the strobe):
every read also compares `rddata_q` after the strobe with the reference's data-bus value; phase 3,
phase 7 and both X seeds PASS, the four controls are detected.

### Not covered
- CTRL bit 7 (FPGA reconfiguration): no behaviour in the reference model; in the port it restarts
  VERA's power-on reset; the differential test builds the port with `RECONFIG_RESET=0`.
- `ext_reset` (tied to 0 in the differential test).
- Power-up VRAM contents: both models start at zero (`--x-initial 0`); the real SPRAM content
  after configuration is unknown (the KERNAL clears what it uses).
- The real SPRAM's output in a write cycle (see above), the real EBR read-during-write of the
  same address, and Radiant's `pmi_dsp` defaults: modelled by yosys' models / assumptions.
- Bus timing other than the modelled 8 MHz strobe shape; no 4 / 2 MHz.
- The composite encoder's luma clamps and the no-burst active case (lines above).
- Toggle and branch coverage were not measured (line coverage only).

## Machine reset
`ext_reset` (x16_sys `rst`, every machine reset) resets VERA as its power-on does -- registers,
FX, layers, composer, sprite engine, PSG / PCM, SPI -- except `video_vga` / `video_composite`,
which keep the power-on reset only, so the HDMI timing never jumps.  `audio/psg.v` clears the 16
voices' attributes (64 bytes) on every reset, as the emulator's `psg_reset`.  VRAM, palette and
sprite attribute RAM keep their contents (the KERNAL rewrites palette and sprite attributes).
It is needed because the R49 KERNAL never resets VERA (screen_init clears CTRL but not FX_CTRL):
without it, a program's FX state survives a reset and the screen editor fails.  Guarded by
`sim/x16b` mode `X16B_VRESET=1`.

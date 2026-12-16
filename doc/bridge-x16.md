# The X16 core and the Linux module: bridge interface

The FPGA talks to the Linux module (Radxa CM3) through `rk_bridge` (`k325t/vhdl/rk_bridge.vhdl`):
an SPI slave, mode 0, MSB first.  The general protocol (STATUS, SD, INPUT, IPROG, Ethernet frames)
is described in the harness repository (https://github.com/beniacm/mega65-k325t-cm4, README section
"rk_bridge SPI protocol"); this file lists what the X16 core (core id 5) adds or uses differently.
Multi-byte values are big endian unless stated.  The module side is `m65d` / `m65io` in the harness
repository and the X16 modules in `k325t/module/` here.

## Frames used by the X16 core

| cmd | frame | X16 core |
|---|---|---|
| `01` STATUS | `01`, dummy, then STATUS bytes | 'M' 'e' ..., byte 51 = capabilities, byte 52 = core id 5, X16 bytes 60..219 below |
| `10`-`15` SD | as in the harness | SD card emulator on VERA's SPI pins: SD_PUT `10`, SD_GET `11`, SD_WACK `12`, read error `13`, SD_PREF `14`, SD_INVAL `15` |
| `16` SD_WNAK | `16` | the server refuses the captured write block (see "Refused writes") |
| `30` INPUT | as in the harness | ctrl b0 = hold the machine in reset; ctrl b1 = NMI button (one NMI per rising edge) |
| `60` IPROG | as in the harness | core switching |
| `70` VIDEO | ctrl byte | only in a build with `X16_LINUX_FB=1`: b0 = show the module's BT.656 picture instead of the X16's (in VERA's timing), b1 / b2 = the receiver's capture edge / chroma order.  The default build accepts and ignores it (STATUS 59 still echoes it) |
| `90` CORE_PUT | `90`, len_hi, len_lo, len bytes (1..2047) | one mailbox frame; committed when exactly len bytes arrived and a slot was free; send only while STATUS 61 > 0 |

## CORE_PUT sub-commands (first payload byte)

| sub | data | effect |
|---|---|---|
| `01` ROM_WRITE | addr[18:16] addr[15:8] addr[7:0], data | ROM bytes, accepted only while the machine is held in reset; a frame starting at address 0 starts a new load (STATUS 60 b3 drops, the byte count restarts) |
| `02` KEYS | IBM key numbers (bit 7 = release) | the SMC model's key queue (the SMC's own numbering: extended keys have their own numbers) |
| `03` MOUSE | PS/2 packet bytes | the SMC model's mouse queue |
| `04` RTC_SET | sec min hour wkday date month year (BCD) | loads the RTC model and starts its oscillator |
| `05` PADS | present mask, then 4 x 2 bytes little endian (bits 0..11: B Y Select Start Up Down Left Right A X L R, 1 = pressed) | SNES pad state (levels) |
| `06` NV_WRITE | first address, bytes | preloads the RTC's 64-byte SRAM (use while the machine is held, before the KERNAL reads its profile) |
| `07` NV_CLEAR | - | clears the NVRAM dirty flag |
| `08` RAM_WRITE | addr[23:16] addr[15:8] addr[7:0], data | RAM bytes, taken only while the CPU is halted: 0x00000-0x09EFF low RAM, 0x10000 + bank x 0x2000 + offset banked RAM (1 MB build: banks 128 and above are dropped) |
| `09` HALT | bit 0 | 1 = stop the CPU at its next opcode fetch (STATUS 60 b7 shows it), 0 = continue |
| `0A` PEEK | addr_hi addr_lo | copy 64 bytes of low RAM from addr into STATUS 156..219 (interface version 5) |
| `0B` CONFIG | one byte | only in builds with `X16_CPU816` and / or `X16_TURBO` (other builds count it in STATUS 71): b4 = CPU select (0 = 65C02, 1 = 65C816; taken at the next machine reset, kept until the FPGA is configured again), b1:0 = CPU speed (0 = 8 MHz, 1 = 16 MHz, 2 = 24 MHz; in effect at the next completed CPU cycle; cleared by every machine reset).  The interface version stays 6. |

## STATUS bytes of the X16 core

Byte 51 (common header, the same meaning in every core): core capabilities.  b7 = 1: the byte is valid
(older bitstreams read 0x00); b0 = 1: the bitstream has the Linux picture (VIDEO `70` b0 switches the
HDMI output to it); b6..b1 reserved, 0.  The X16 core: 0x80 by default, 0x81 with `X16_LINUX_FB=1`.

| byte | content |
|---|---|
| 60 | b0 toggles on every power-off request (SMC `$01 $00`), b1 toggles on every SMC reset request, b2 NVRAM dirty, b3 ROM valid (a whole 256 KB ROM since the last load began at address 0; kept across machine resets), b4 machine in reset, b5 waiting for the first ROM, b6 the module's picture shown (0 without the picture), b7 CPU halted |
| 61 | mailbox slots free (0..2) |
| 62 | SMC activity LED |
| 63 | frames parsed (wraps) |
| 64 | 'X' |
| 65 | interface version: 2 ROM / keys / mouse / RTC / NVRAM; 3 + halt / RAM write; 4 + SD_WNAK; 5 + RAM peek; 6 + byte 51, banked RAM per build (1 MB by default) |
| 66-67 | VSYNC count |
| 68-70 | ROM bytes of the last load |
| 71 | dropped bytes / unknown sub-commands (wraps) |
| 72-135 | the RTC's 64-byte SRAM (rescanned continuously: read twice and compare) |
| 136-139 | Linux picture receiver diagnostics (0 without the picture) |
| 140 | builds with `X16_CPU816` / `X16_TURBO`: the last CONFIG byte as received (0 otherwise) |
| 141 | same builds: b7 turbo option present, b6 CPU816 option present, b4 the 65C816 runs, b1:0 the speed in effect (0 otherwise) |
| 152-153 | address of the last PEEK |
| 154 | peek count: advances when 156..219 hold the 64 bytes from that address |
| 156-219 | the peeked bytes (0 from $9F00 on) |

## Refused writes (SD_WNAK, interface version >= 4)

The X16's SD driver (CMDR-DOS, `fat32/sdcard.s` in the ROM sources) sends a write block and its two
CRC bytes and deselects the card without reading the data response, so the write call itself always
returns success.  The SD emulator keeps the card busy until the module acks (`12`) or refuses (`16`) the
block; the driver's next select waits for that.  After a refusal the emulator fails the card's next
answers until CMDR-DOS has been told:

- every CMD17 / CMD24 answers R1 = $20 (the driver's write path reports WRITE ERROR at once, its read
  path gives up after about 0.35 s: READ ERROR);
- CMD13 (CMDR-DOS's "same card?" check at every LISTEN / TALK) reports an error, so the DOS
  re-initialises the card and drops all of its cached state, including the current directory
  (it is `/` again afterwards);
- CMD0 is never failed (a card that does not initialise makes CMDR-DOS hand device 8 to the IEC bus,
  where BASIC's status read waits forever); once a data command has failed, the next CMD0 clears the
  state.  A machine reset clears it as well.

So a refused block in the middle of an operation ends that operation with an error; a refused LAST
write of an operation (for example the directory entry's final update after SAVE) cannot be reported by
that operation (CMDR-DOS has already printed `00, OK`) and makes the next command that touches the card
fail instead.  `m65io` sends SD_WNAK only for definitive refusals (device read-only or write error, a
write outside the X16 window, the boot-signature guard) and only when STATUS 65 >= 4.

## RAM peek (interface version 5)

The board top keeps a copy of low RAM ($0000-$9EFF), written exactly like the machine's own RAM: the
CPU's writes below $9F00 and the bridge's RAM_WRITE port while halted (both start all zero, and nothing
else writes low RAM).  PEEK reads that copy, so it never halts the CPU or takes a bus cycle.  Read STATUS
(at least 2 + 220 bytes) until bytes 152-153 show the address and byte 154 has advanced, then once more,
and take the bytes when both frames agree.  Banked RAM and I/O are not covered.  `blnsw` ($037B, an
address the ROM keeps fixed) is 0 while the screen editor waits for a line (READY. or a BASIC INPUT).

## Machine reset

INPUT ctrl b0, SW3, an SMC reset request (including Ctrl+Alt+Del through the SMC model) and the ROM
wait after configuration all reset: the CPU and the bank registers, the VIAs, the YM2151, VERA
(registers, FX, layers, composer, sprite engine, PSG, PCM, SPI; its video timing keeps running so the
HDMI picture never jumps) and the SMC / RTC I2C engines.  Kept: ROM, RAM, VRAM, palette and sprite
attribute RAM (the KERNAL rewrites the last two), the RTC's time and SRAM, the SMC's queues, the SD
card's state (the KERNAL sends CMD0).

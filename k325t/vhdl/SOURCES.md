# Files copied from the MEGA65 core for the K325T

Source: the K325T fork of mega65-core, https://github.com/beniacm/mega65-core-k325t-cm4 (branch
`qmtech-k325t-cm4`, fork of https://github.com/MEGA65/mega65-core), commit
`2d8929ec7ae8d3824a23066c9e13808495f75ef0` (2026-12-04), `src/vhdl/`.
Copied (byte for byte, `git show 2d8929ec7:src/vhdl/<file>`; changes marked below):

| file | role here | licence |
|---|---|---|
| `rk_bridge.vhdl` | SPI service bridge to the Linux module (STATUS, INPUT ctrl, IPROG, SD) | mega65-core default: LGPL-3 (`LICENSE-mega65-core.txt`, "unless otherwise marked"); written for the K325T port. **Changed here** (2026-12-04): command 0x90 CORE_PUT and the core_rx_* ports, behind the generic CORE_PUT (default false = byte-identical behaviour to the original); board top 3: port core_stat = STATUS bytes 72..151 (default all zero = as before: those bytes read 0); 2026-12-09: port caps = STATUS byte 51, core capabilities (default 0 = as before) |
| `sd_emu.vhdl` | SPI-mode SDHC card emulator (generic SYNC_IN for an SD master in another clock domain: here VERA's SPI at 12.5 MHz, emulator at 100 MHz, as the C64 port uses it with M2M's 25 MHz SD controller) | as rk_bridge (LGPL-3 default); changes for the X16 (2026-12-04): CMD13 SEND_STATUS answers R2 = 00 00 (the X16 DOS checks the card with it before every access; "illegal command" made it remount and fail); **writes**: the request to the bridge rises when the block and its CRC are in, survives a deselect, and the card shows busy while it is pending (the X16 driver deselects right after the CRC without reading the data response: every X16 write was lost); port `abort` (machine reset) drops a pending request; CMD25 answers "illegal command" (CMDR-DOS uses CMD24 only) |
| `rk_iprog.vhdl` | warm boot into a flash address (bridge command 0x60) via ICAPE2 | as above |
| `vga_to_hdmi.vhdl` | HDMI encoder with audio packets (Tyto project) | LGPL-3 or later, (C) 2020 Adam Barnes (header) |
| `hdmi_tx_encoder.vhdl` | TMDS / TERC4 encoder | LGPL-3 or later, (C) 2020 Adam Barnes (header) |
| `types_pkg.vhdl` | array types used by the two above | LGPL-3 or later, (C) 2020 Adam Barnes (header) |
| `serialiser_10to1_selectio.vhdl` | fabric 10:1 serialiser + OBUFDS | LGPL-3 or later, (C) 2022 Paul Gardner-Stephen / Adam Barnes (header) |
| `../rtl/bt656_video.v` | BT.656 decoder (the Radxa CM3's picture), copied unchanged from the same fork, src/verilog (commit ceee5f7ad) | as rk_bridge (LGPL-3 default) |
| `../rtl/linux_fb_x16.v` | Verilog port of the same fork's src/vhdl/linux_fb.vhdl (commit ceee5f7ad; BT.656 variant), read side changed: centre 640x480 window at VERA's timing | as rk_bridge (LGPL-3 default) |

The pin and configuration constraints in `../xdc/` are derived from `qmtech-k325t-cm4.xdc` with
the Radxa CM3 bus section `qmtech-k325t-cm4-radxacm3-bus.xdc` of the same commit (see the
comments there).

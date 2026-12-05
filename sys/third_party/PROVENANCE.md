# Third-party blocks of sys/ (imported unmodified)

| dir | source | version | licence (in the files) |
|---|---|---|---|
| `ikaopm/` | github.com/ika-musume/IKAOPM, `src/IKAOPM.v` + `src/IKAOPM_modules/` | commit 08a5b40ed144 (2024-08-31) | BSD 2-Clause, (c) 2022 Raki (`ikaopm/LICENSE`) |
| `via6522/iecdrv_via6522.vhd` | the MiSTer C64 core's 1541 drive VIA (https://github.com/MiSTer-devel/C64_MiSTer, `rtl/iec_drive/`) as carried by C64MEGA65 (https://github.com/MJoergen/C64MEGA65, `CORE/C64_MiSTerMEGA65/rtl/iec_drive/`) | as in the C64MEGA65 V5.2 fork used by this project | "GPL 3.0 - Free to use, distribute and change to your own needs", Gideon Zweijtzer (file header) |

The VIA is VHDL: Vivado reads it directly; the Verilator bench converts it to a Verilog netlist with
`ghdl --synth` at build time (sim/sys/build.sh).  Because of the VIA, a bitstream containing x16_sys is
GPL-3.0 as a whole (the other parts are MIT / BSD and GPL-compatible).

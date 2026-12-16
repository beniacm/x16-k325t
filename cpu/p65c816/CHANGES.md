# p65c816: changes against upstream (SNES_MiSTer rtl/65C816)

| # | file | change | proof (sim/cpu816, doc/cpu816.md) |
|---|---|---|---|
| 01 | P65C816.vhd | emulation mode: the P byte pushed by IRQ / NMI has B = 0; only BRK / PHP push B = 1 (upstream pushed P(4), forced to 1 in emulation mode, so every IRQ looked like a BRK to the KERNAL) | directed bench S2; control without it fails exactly the 5 emulation IRQ / NMI B checks |
| 02 | AddrGen.vhd | emulation mode, DL /= 0: dp,X / dp,Y / (dp,X) index add carries into DH | SingleStepTests 65816 v1 |
| 03 | P65C816.vhd | emulation mode, DL /= 0: the direct-page pointer + 1 does not wrap in the page | same vectors |
| 04 | P65C816.vhd | emulation mode RMW: the modify cycle writes the unmodified byte (VDA = VPA = 0) | same vectors (28 RMW opcodes) |
| 05 | MCode.vhd | (dp) and (dp),Y fetch their pointer with address mode "0111": in emulation mode with DL = 0 the pointer high byte wraps inside the direct page, as on the 65C02 (LDA ($FF),Y reads the high byte from $00) | SingleStepTests wdc65c02 v1 on the core in emulation mode: 16 opcodes failed without it (the $FF pointer cases), 0 with it; the 65816 vectors never have D = 0 |
| 06 | MCode.vhd | the unused rows of the microcode table are 0 instead of "X" (Vivado critical warning Synth 8-5550); the configuration data of the X16 build is unchanged by it | build comparison |

Patches 01-04 come from the 2026-12-09 qualification of the same core in another local line (not published);
05 and 06 are new.

# One SD card for both machines: the X16 card in a partition of the MEGA65's card

The MEGA65's card keeps p1 (FAT32, type 0C) and p2 (type 41, the MEGA65 system partition).  p1 is
shrunk in place, and MBR entry 3 (type DA) gets the space; inside it is a complete card for the X16:
its own MBR and one FAT32 partition.  m65io (harness) serves entry 3 to core 5 as a window and the
whole card to every other core.  Tool: `k325t/module/x16part.py` (installed on the module as
`/root/m65/x16/x16part.py`, from the harness).  It changes the partition table and the FAT: back up
the card first.

## Layout (example: the 32 GB card of the test board)

| card sectors | content | read by |
|---|---|---|
| 0 | MBR: entry 1 p1, entry 2 p2, entry 3 p3 | all |
| 1 | MEGA65 settings sector (untouched) | MEGA65 |
| 2048 .. 27,265,023 | p1 FAT32 (type 0C), shrunk in place from 27.12 GiB to 13.00 GiB | MEGA65 |
| 27,265,024 .. 56,877,053 | p3, type DA, 14.12 GiB: the X16's card | X16 (through m65io's window) |
| 56,877,054 .. 61,071,357 | p2 type 41, not moved, not changed | MEGA65 |

Inside p3: an MBR with one FAT32 partition (type 0C) at sector 2048, made by mkfs.fat with 2 FATs, 32
reserved sectors and 32 KB clusters (the `format` step halves the cluster size when p3 is too small
for that).

## Why these choices

- **Type DA**: HYPPO (`dos_consider_partition_entry`), the freezer (`parse_partition_entry`, which
  keeps the LAST 0B / 0C entry), megaflash and CMDR-DOS look at 0B / 0C / 41 only, so p3 is invisible
  to the MEGA65 and must not be 0B / 0C on the outer card.  Linux creates mmcblk1p3 for any type.
- **CMDR-DOS (ROM R49) needs** an MBR entry 0B / 0C, 55 AA, exactly 2 FATs, a root entry count of 0, a
  power-of-two cluster size up to 128 sectors, 512-byte sectors.  It reads the free count from FSInfo.
- **32 KB clusters**: CMDR-DOS searches free clusters linearly from cluster 2; 4 KB clusters would
  make its FAT 8 times larger.
- **Bad-cluster marks after the shrink**: the FAT keeps its old size.  HYPPO, fsck and Linux stop at
  the BPB's cluster count, but the freezer's makedisk (`fat32_create_contiguous_file`,
  `fat32_allocate_cluster`) searches the whole FAT for zero entries and would allocate inside p3.
  `shrink` therefore writes 0FFFFFF7 into every FAT entry past the new cluster count, in both FATs,
  after checking they are all zero.  fsck stays clean (it never reads that far).

## Procedure (on the module, as root)

`<card>` = the card's block device (Radxa CM3: `/dev/mmcblk1`).  Every writing step is a dry run
unless `--apply` is given; with `--apply` it saves every sector it changes into the `--save` directory
(sha256 before / after), opens the card exclusively (refused while m65io holds it), writes, fsyncs and
reads back.

1. Run the X16 core (`m65ctl core slot1`), so the MEGA65 boots fresh afterwards; stop the daemons:
   `systemctl stop m65d m65io`; `fuser -v <card> <card>p*` must print nothing.
2. `python3 -I x16part.py info <card>`: shows the layout and the lowest p1 size that keeps every used
   cluster.  `fsck.vfat -n <card>p1` must be clean.  `python3 -I x16part.py manifest <card> p1 --out
   p1_before.txt` lists every file with its md5.
3. `python3 -I x16part.py shrink <card> --p1-sectors <n> --save save_card --apply`, then
   `blockdev --rereadpt <card>`; fsck clean; the manifest again, identical to p1_before.txt.
4. `python3 -I x16part.py addp3 <card> --save save_card --apply`, `blockdev --rereadpt <card>`.
5. `python3 -I x16part.py format <card> --save save_card --apply`.
6. Files: `python3 -I x16part.py fill <card> <files>... --apply`, or later with m65d's `x16card` command.
7. In `/root/m65/m65d.env`: `M65_X16_PART=3` (and `M65_X16_IMAGE=<image>` as the fallback if wanted),
   then `systemctl start m65io m65d`.  The m65io log shows `core 5: serving <card>#p3@<start>+<length>`.

Undo: `python3 -I x16part.py undo save_card --dev <card> --apply` restores every saved range in reverse
order; it refuses the X16 area once files were put on the X16 card (`--force` restores it anyway,
`--steps shrink,addp3` leaves it as free p1 space).

## m65io: the window (harness `rockchip/m65io.c`)

- With `M65_X16_PART=3`, core 5 gets MBR entry 3 of the card m65io already holds: same file, offset =
  entry start, length = entry length.  The entry must have type `M65_X16_PART_TYPE` (default `da`), a
  boot flag 00 / 80, start >= 1, length >= 2048, lie inside the card and overlap no other entry;
  otherwise m65io logs why and serves `M65_X16_IMAGE` (no image: no card for core 5).
- Reads outside the window get the out-of-range answer; writes outside are refused (SD_WNAK on
  interface version >= 4).  The boot-signature guard is relative to the window (sectors 0 and 2048).
  Read-ahead and its cache tags work at window offset + LBA.
- The core id must agree in two sane STATUS frames before the served card changes; every core change
  and every return of the bridge sends SD_INVAL and resets the read-ahead; buffered writes are synced
  first.  Stats: `img=<card>#p3@<start>+<length>`.

## Files on the X16 card (m65d `x16card`, harness `rockchip/m65x16card.py`)

`x16card ls [dir] | df | get <path> | put <upload name> [dir] | rm <path> | mkdir <path>` on m65d's
control port (`m65ctl`, the viewer).  Paths are the rest of the line (blanks allowed) and match the
long or the 8.3 name.  Reads work at any time; writes while the X16 core runs hold the machine in reset
for the change and restart it (CMDR-DOS caches its FAT and directories).  Uploads come from
`/run/m65/upload/`; `get` copies to `/run/m65/upload/out/NNN_<name>`.

## Tests (offline)

| test | what |
|---|---|
| `k325t/module/test/test_x16part.sh <work dir>` | x16part.py on a synthetic MEGA65-style card: refusals, shrink (fsck clean, files identical), addp3, format, fill, p2 unchanged, undo restores byte for byte |
| `k325t/module/test/test_m65io_window.py [--controls] <m65io.c> <work dir>` | the harness's m65io.c with `k325t/module/test/fake_bridge.c`: the window, image fallbacks, SD_INVAL, refused writes / SD_WNAK; the controls are one-line defects that must be detected |
| `k325t/module/test/test_m65x16card.py <work dir>` | the x16card operations on a synthetic card, names with blanks, consistency check; `k325t/module/test/controls_m65x16card.sh <work dir>`: its failing controls |
| `k325t/module/test_m65x16.py [<dir with m65d.py m65input.py m65io.c>]` | key numbers, ROM load, x16prg, peek / state, key log against a bridge model; with the harness files also m65d's X16 commands; `k325t/module/test/controls_m65x16.py <dir> <work dir>`: its failing controls |

#!/bin/bash
# Failing controls: rebuild the port with one deliberate one-line defect and show that the
# differential test reports mismatches.  The defect is applied to a copy in sim/out/; vera/rtl
# is never touched.  Usage: control.sh <ram|dsp|palette|sample> [script ...]
set -e
. "$(dirname "$0")/sources.sh"
kind="$1"; shift
D="$OUT/defect_$kind"
rm -rf "$D"; mkdir -p "$D"; cp -r "$ROOT/vera/rtl/." "$D/"
case "$kind" in
  ram)      # nibble lane 3 takes lane 2's write enable
            f="$D/main_ram.v"; old='if (bus_write \&\& bus_wrnibblesel\[n\])'
            new='if (bus_write \&\& bus_wrnibblesel[(n == 3) ? 2 : n])' ;;
  dsp)      # accumulator subtracts where it should add
            f="$D/mult_accum.v"; old='wire \[31:0\] sum     = add_or_sub ?'
            new='wire [31:0] sum     = !add_or_sub ?' ;;
  palette)  # palette read address bit 0 stuck at 0
            f="$D/palette_ram.v"; old='rd_data_o <= mem\[rd_addr_i\];'
            new='rd_data_o <= mem[{rd_addr_i[7:1], 1'"'"'b0}];' ;;
  sample)   # the CPU-side read sample is taken on write cycles only: reads see stale data
            # (VERA's own read mux stays right: only the sampled-read check can see this)
            f="$D/vera_cpu_port.v"; old='if (bus_read)  rd_sample  <= bus_rddata;'
            new='if (bus_write) rd_sample  <= bus_rddata;' ;;
  *) echo "unknown defect $kind"; exit 2 ;;
esac
grep -q "$old" "$f" || { echo "pattern not found in $f"; exit 2; }
sed -i "s/$old/$new/" "$f"
echo "defect '$kind': $(diff "$ROOT/vera/rtl/$(basename "$f")" "$f" | grep '^>' | sed 's/^> *//')"
PORT_RTL="$D" TAG="defect_$kind" "$HERE/build.sh" > "$OUT/build_defect_$kind.log" 2>&1
VDIFF_MAXREP=3 nice -n 19 "$OUT/vdiff_defect_$kind" "$@" && { echo "CONTROL FAILED: defect not detected"; exit 1; }
echo "CONTROL OK: defect '$kind' detected"

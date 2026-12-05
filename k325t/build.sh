#!/bin/bash
# build.sh -- milestone-1 bitstream.  Waits for the single FPGA build slot (no other Vivado for
# two checks 3 minutes apart), builds with at most 8 threads at nice 19, keeps the .bit and the
# reports under $BITDIR (default build/bit/), deletes its run directory.  Usage: k325t/build.sh [name]
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NAME="${1:-x16_m1_k325t_radxacm3}"
TCL="${TCL:-build.tcl}"        # build_x16.tcl for board top 2
LOG="${LOG:-}"
BITDIR=${BITDIR:-$ROOT/build/bit}   # bitstream + reports (git-ignored)
RUN="$ROOT/k325t/build_run_$NAME"            # git-ignored (build/ pattern is not enough: explicit)
VIVADO="${VIVADO:-$HOME/Xilinx/2025.2.1/Vivado/bin/vivado}"
# build rule (2026-12-04 19:00): start when the 1-minute load average is below MAX_LOAD (13) and fewer
# than MAX_VIVADO (6) Vivado processes run; VIVADO_THREADS (4) threads, nice 19.  After a launch the
# next judgement waits 2 minutes (the waiting runs of this script check every 2 minutes).
MAX_VIVADO="${MAX_VIVADO:-6}"
MAX_LOAD="${MAX_LOAD:-13}"
export VIVADO_THREADS="${VIVADO_THREADS:-4}"
while true; do
    n=$(ps -eo args | grep -c "[u]nwrapped/lnx64.o/vivado")
    load=$(cut -d' ' -f1 /proc/loadavg)
    if [ "$n" -lt "$MAX_VIVADO" ] && python3 -c "import sys; sys.exit(0 if $load < $MAX_LOAD else 1)"; then
        echo "$(date '+%F %T') $n Vivado processes, load $load: starting"; break
    fi
    echo "$(date '+%F %T') $n Vivado processes, load $load: waiting"; python3 -c "import time; time.sleep(120)"
done
avail=$(df --output=avail -k / | tail -1)
[ "$avail" -lt $((3 * 1024 * 1024)) ] && { echo "less than 3 GB free on /: not building"; exit 1; }
rm -rf "$RUN"; mkdir -p "$RUN" "$BITDIR"
cd "$RUN"
[ "$TCL" = build.tcl ] && python3 -I "$ROOT/k325t/tools/m1_program.py" m1_program.hex
echo "START $(date '+%F %T') commit $(git -C "$ROOT" rev-parse --short HEAD) dirty $(git -C "$ROOT" status --short -- vera k325t | wc -l)"
nice -n 19 "$VIVADO" -mode batch -nojournal -log "$RUN/vivado.log" -source "$ROOT/k325t/$TCL" \
    -tclargs "$ROOT" "$RUN/$NAME"
rc=$?
echo "VIVADO_RC=$rc END $(date '+%F %T')"
for f in "$RUN/$NAME".bit "$RUN/$NAME"_*.rpt "$RUN/vivado.log"; do [ -f "$f" ] && cp "$f" "$BITDIR/"; done
cp "$RUN/vivado.log" "$BITDIR/${NAME}_vivado.log" 2>/dev/null
[ -f "$BITDIR/$NAME.bit" ] && ls -l "$BITDIR/$NAME.bit" && md5sum "$BITDIR/$NAME.bit"
cd "$ROOT" && rm -rf "$RUN"
exit $rc

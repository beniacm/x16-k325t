#!/bin/bash
# Failing controls for test_m65x16card.py: one defect each in a copy of m65x16card.py; all must FAIL.
# Usage: controls_m65x16card.sh <work dir>
M="$(cd "$(dirname "$0")/.." && pwd)"; D="$1/ctl"; rm -rf "$D"; mkdir -p "$D/test"
cp "$M/test/test_m65x16card.py" "$D/test/"
bad=0
for ctl in '        if kind == "dir":|        if False:' '            if n:|            if False:' \
           '        if running:\n            self.hold(True)|        if False:\n            self.hold(True)' \
           '            if _stats().get("wr") == w0:|            if True:' \
           '            full = path + "/" + (long_name or short)|            full = path + "/" + short' \
           '    safe = re.sub(r"[^A-Za-z0-9._~-]", "_", name)[:120] or "_"|    safe = name' \
           '    arg = p[1].strip() if len(p) > 1 else ""|    arg = p[1].split()[0] if len(p) > 1 else ""' \
           '                        if sh and sh != p[1:]:|                        if False:'; do
    cp "$M/m65x16card.py" "$D/m65x16card.py"; cp "$M/x16part.py" "$D/x16part.py"
    f="$D/m65x16card.py"; case "$ctl" in *long_name*) f="$D/x16part.py";; esac
    python3 -I - "$f" "$ctl" <<'PY'
import sys
p, ctl = sys.argv[1], sys.argv[2]
a, b = ctl.split("|"); a = a.replace("\\n", "\n"); b = b.replace("\\n", "\n")
s = open(p).read(); assert s.count(a) == 1, a; open(p, "w").write(s.replace(a, b))
PY
    if python3 -I "$D/test/test_m65x16card.py" "$1/ctlrun" > "$D/out.txt" 2>&1; then
        echo "control '${ctl%%|*}' NOT DETECTED"; bad=$((bad + 1))
    else echo "control '${ctl%%|*}' DETECTED"; fi
done
echo "CARD CONTROLS $([ $bad = 0 ] && echo ALL DETECTED || echo "$bad NOT DETECTED")"; exit $bad

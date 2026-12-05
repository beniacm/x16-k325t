#!/usr/bin/env python3
"""Copy the yosys iCE40 simulation models that the reference build needs (SB_SPRAM256KA,
SB_MAC16, SB_RAM40_4K) out of an installed yosys (share/yosys/ice40/cells_sim.v) into one
file, without their `specify` timing blocks.  Usage: extract_ice40_models.py <cells_sim.v> <out.v>"""
import re, sys

src = open(sys.argv[1]).read()
want = ["SB_SPRAM256KA", "SB_MAC16", "SB_RAM40_4K"]
out = ["// Extracted from %s by sim/ref/extract_ice40_models.py (yosys, ISC licence)." % sys.argv[1],
       "`define ICE40_DEFAULT_ASSIGNMENT_V(v) = v",
       "`define ICE40_DEFAULT_ASSIGNMENT_0 = 1'b0",
       "`define ICE40_DEFAULT_ASSIGNMENT_1 = 1'b1", ""]
for name in want:
    m = re.search(r"^module %s \(.*?^endmodule" % name, src, re.S | re.M)
    if not m:
        sys.exit("module %s not found" % name)
    body = re.sub(r"^\s*specify\b.*?^\s*endspecify\b", "", m.group(0), flags=re.S | re.M)
    out.append(body)
    out.append("")
open(sys.argv[2], "w").write("\n".join(out))

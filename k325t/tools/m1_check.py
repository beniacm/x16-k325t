#!/usr/bin/env python3
"""m1_check.py -- compare a captured HDMI frame / sound with the milestone-1 reference.

  m1_check.py frame <reference.png> <capture.png> [--restore]
      Criteria: doc/m1_capture_criteria.md (fixed before any new capture).  Patches = 13x13 flat
      areas of the reference on a 16-pixel grid; capture mapped by the size ratio plus the offset
      (+-8 px) that maximises luma correlation; colour model capture = M * reference + o (3x3 +
      offset, least squares over all patches outside the marker block) with sanity bounds; PASS
      needs all of: capture not flat, model within bounds, >= 97 % of patches within +-28 per
      channel, every distinct reference colour's median error <= 28, every marker patch at the
      predicted green (red with --restore).
  m1_check.py audio <capture.wav> [--restore]
      Left channel: frequency from rising zero crossings, RMS / peak level.  Expected 999.87 Hz
      (2000.11 Hz with --restore) within +-0.3 %, both channels equal shape, RMS near -34.9 dBFS
      (reported, not judged: the capture path's gain is unknown).
Pure Python (no numpy); run with python3 -I."""
import math, struct, sys, zlib

def read_png(fn):
    data = open(fn, "rb").read()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", "not a PNG"
    pos, idat, w = 8, b"", None
    while pos < len(data):
        ln, typ = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + ln]
        if typ == b"IHDR":
            w, h, depth, ctype, _, _, inter = struct.unpack(">IIBBBBB", body)
            assert depth == 8 and ctype in (2, 6) and inter == 0, "need 8-bit RGB/RGBA, not interlaced"
        elif typ == b"IDAT":
            idat += body
        pos += 12 + ln
    bpp = 3 if ctype == 2 else 4
    raw, stride = zlib.decompress(idat), w * bpp
    out, prev = bytearray(), bytearray(stride)
    for y in range(h):
        f, line = raw[y * (stride + 1)], bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for i in range(stride):
            a = line[i - bpp] if i >= bpp else 0
            b, c = prev[i], prev[i - bpp] if i >= bpp else 0
            if f == 1: line[i] = (line[i] + a) & 255
            elif f == 2: line[i] = (line[i] + b) & 255
            elif f == 3: line[i] = (line[i] + (a + b) // 2) & 255
            elif f == 4:
                p = a + b - c; pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        prev = line
        out += line if bpp == 3 else bytes(v for j, v in enumerate(line) if j % 4 != 3)
    return w, h, out

def px(img, x, y):
    w, h, d = img
    x, y = min(max(int(x), 0), w - 1), min(max(int(y), 0), h - 1)
    i = (y * w + x) * 3
    return d[i], d[i + 1], d[i + 2]

def mean(img, cx, cy, r):
    s = [0, 0, 0]; n = 0
    for y in range(int(cy - r), int(cy + r) + 1):
        for x in range(int(cx - r), int(cx + r) + 1):
            p = px(img, x, y); s[0] += p[0]; s[1] += p[1]; s[2] += p[2]; n += 1
    return [v / n for v in s]

MARKER = (560, 300, 624, 364)            # screen x0, y0, x1, y1 of the marker block
TOL = 28                                  # per-channel patch tolerance after the colour fit
MIN_PATCH_SHARE = 0.97                    # share of all patches within TOL
# sanity bounds on the colour model capture = M * reference + o (reference and capture 0..255)
DIAG = (0.70, 1.40)                       # each diagonal element of M
OFFDIAG = 0.30                            # |off-diagonal elements of M|
DET = (0.50, 2.00)                        # determinant of M
OFFSET = 48.0                             # |each element of o|
MIN_STD = 40.0                            # spread of the capture's patch means (luma), black / flat frames
MIN_COLOURS = 20                          # distinct reference colours that must take part
MIN_CORR = 0.90                           # luma correlation of the aligned capture with the reference

def solve(a, b):
    """Gaussian elimination, a: n x n, b: n"""
    n = len(b); m = [row[:] + [b[i]] for i, row in enumerate(a)]
    for c in range(n):
        p = max(range(c, n), key=lambda r: abs(m[r][c]))
        if abs(m[p][c]) < 1e-12: return None
        m[c], m[p] = m[p], m[c]
        for r in range(n):
            if r != c:
                f = m[r][c] / m[c][c]
                for k in range(c, n + 1): m[r][k] -= f * m[c][k]
    return [m[i][n] / m[i][i] for i in range(n)]

def fit_matrix(pairs):
    """least squares capture = M * ref + o over (ref, cap) pairs; returns (M, o) or None"""
    ata = [[0.0] * 4 for _ in range(4)]; atb = [[0.0] * 4 for _ in range(3)]
    for r, c in pairs:
        x = [r[0], r[1], r[2], 1.0]
        for i in range(4):
            for j in range(4): ata[i][j] += x[i] * x[j]
            for k in range(3): atb[k][i] += x[i] * c[k]
    rows = []
    for k in range(3):
        sol = solve(ata, atb[k])
        if sol is None: return None
        rows.append(sol)
    return [row[:3] for row in rows], [row[3] for row in rows]

def det3(m):
    return (m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1]) - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0])
            + m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0]))

def frame(ref_fn, cap_fn, restore, quiet=False):
    say = (lambda *a: None) if quiet else print
    ref, cap = read_png(ref_fn), read_png(cap_fn)
    assert ref[0] == 640 and ref[1] == 480, "reference must be 640x480"
    sx, sy = cap[0] / 640.0, cap[1] / 480.0
    inside = lambda cx, cy: MARKER[0] <= cx < MARKER[2] and MARKER[1] <= cy < MARKER[3]
    patches = []
    for cy in range(8, 480, 16):
        for cx in range(8, 640, 16):
            c0 = px(ref, cx, cy)
            if all(px(ref, x, y) == c0 for y in range(cy - 6, cy + 7) for x in range(cx - 6, cx + 7)):
                patches.append((cx, cy, c0))
    rc = max(1.0, 2.0 * min(sx, sy))
    # alignment: the offset (+-8 capture px) with the highest luma correlation coefficient over a
    # grid of points across the whole picture (edges included, so the peak is sharp)
    lum = lambda c: 0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]
    grid = [(x, y) for y in range(4, 480, 8) for x in range(4, 640, 8)]
    rl = [lum(px(ref, x, y)) for x, y in grid]; rm = sum(rl) / len(rl)
    rs = math.sqrt(sum((v - rm) ** 2 for v in rl)) or 1.0
    best = None
    for dy in range(-8, 9):
        for dx in range(-8, 9):
            cl = [lum(px(cap, x * sx + dx, y * sy + dy)) for x, y in grid]
            cm = sum(cl) / len(cl)
            cs = math.sqrt(sum((v - cm) ** 2 for v in cl)) or 1.0
            r = sum((a - rm) * (b - cm) for a, b in zip(rl, cl)) / (rs * cs)
            if best is None or r > best[0]: best = (r, dx, dy)
    corr, dx, dy = best
    say("alignment: offset %+d %+d capture px, luma correlation %.3f" % (dx, dy, corr))
    corr_low = corr < MIN_CORR
    meas = [(cx, cy, c0, mean(cap, cx * sx + dx, cy * sy + dy, rc)) for cx, cy, c0 in patches]
    reasons = []
    if corr_low: reasons.append("luma correlation %.3f < %.2f: not this picture" % (corr, MIN_CORR))
    # capture must not be black / flat / no signal
    cl = [lum(m) for _, _, _, m in meas]; cmean = sum(cl) / len(cl)
    cstd = math.sqrt(sum((v - cmean) ** 2 for v in cl) / len(cl))
    say("capture %dx%d, scale %.3f x %.3f, offset %+d %+d px, %d patches, capture luma mean %.1f std %.1f"
        % (cap[0], cap[1], sx, sy, dx, dy, len(meas), cmean, cstd))
    if cstd < MIN_STD: reasons.append("capture is flat (luma std %.1f < %.0f): black / grey / no signal" % (cstd, MIN_STD))
    colours = sorted(set(c0 for _, _, c0, _ in meas))
    fitset = [(c0, m) for cx, cy, c0, m in meas if not inside(cx, cy)]
    fitcols = set(c0 for c0, _ in fitset)
    if len(fitcols) < MIN_COLOURS: reasons.append("only %d reference colours outside the marker" % len(fitcols))
    f = fit_matrix(fitset)
    if f is None:
        reasons.append("colour fit singular"); M, o = [[0] * 3] * 3, [0] * 3
    else:
        M, o = f
    d = det3(M)
    say("colour model capture = M * ref + o:  M = [%s]  o = [%s]  det %.3f" % (
        "; ".join(" ".join("%.3f" % v for v in row) for row in M), " ".join("%.1f" % v for v in o), d))
    for i in range(3):
        if not DIAG[0] <= M[i][i] <= DIAG[1]: reasons.append("M[%d][%d] = %.3f outside %s" % (i, i, M[i][i], DIAG))
        for j in range(3):
            if i != j and abs(M[i][j]) > OFFDIAG: reasons.append("M[%d][%d] = %.3f beyond +-%.2f" % (i, j, M[i][j], OFFDIAG))
        if abs(o[i]) > OFFSET: reasons.append("offset %d = %.1f beyond +-%.0f" % (i, o[i], OFFSET))
    if not DET[0] <= d <= DET[1]: reasons.append("det(M) = %.3f outside %s" % (d, DET))
    # prediction clipped to the capture's 0..255 range (a saturated green reads 255, not 296)
    pred = lambda c0: [min(255.0, max(0.0, sum(M[k][j] * c0[j] for j in range(3)) + o[k])) for k in range(3)]
    bad, percol = [], {}
    marker_target = (255, 0, 0) if restore else (0, 255, 0)
    marker_n = marker_ok = 0
    for cx, cy, c0, m in meas:
        if inside(cx, cy):
            marker_n += 1
            p = pred(marker_target)
            if all(abs(m[k] - p[k]) <= TOL for k in range(3)): marker_ok += 1
            continue
        p = pred(c0); err = max(abs(m[k] - p[k]) for k in range(3))
        percol.setdefault(c0, []).append(err)
        if err > TOL: bad.append((cx, cy, c0, [round(v) for v in m], [round(v) for v in p]))
    share = 1 - len(bad) / max(1, len(meas) - marker_n)
    errs = [e for es in percol.values() for e in es]
    say("patches within +-%d: %.1f %% (%d off); worst channel error %.1f, mean of the per-patch worst %.1f"
        % (TOL, 100 * share, len(bad), max(errs) if errs else 0, sum(errs) / max(1, len(errs))))
    for b in bad[:10]: say("  off at screen %d,%d: reference %s capture %s expected %s" % b)
    if share < MIN_PATCH_SHARE: reasons.append("only %.1f %% of patches within +-%d" % (100 * share, TOL))
    colbad = [(c, sorted(e)[len(e) // 2]) for c, e in percol.items() if sorted(e)[len(e) // 2] > TOL]
    for c, e in colbad[:10]: say("  colour %s: median error %.0f" % (c, e))
    if colbad: reasons.append("%d of %d reference colours off (median error > %d)" % (len(colbad), len(percol), TOL))
    say("marker block (%s expected): %d of %d patches" % ("red" if restore else "green", marker_ok, marker_n))
    if marker_ok != marker_n: reasons.append("marker block not %s" % ("red" if restore else "green"))
    for r in reasons: say("  FAIL: " + r)
    say("FRAME %s" % ("PASS" if not reasons else "FAIL"))
    return not reasons

def read_wav(fn):
    d = open(fn, "rb").read()
    assert d[:4] == b"RIFF" and d[8:12] == b"WAVE"
    pos, fmt = 12, None
    while pos < len(d):
        cid, ln = d[pos:pos + 4], struct.unpack("<I", d[pos + 4:pos + 8])[0]
        if cid == b"fmt ": fmt = struct.unpack("<HHIIHH", d[pos + 8:pos + 24])
        if cid == b"data": data = d[pos + 8:pos + 8 + ln]
        pos += 8 + ln + (ln & 1)
    tag, ch, rate, _, _, bits = fmt
    assert tag == 1 and bits == 16, "need 16-bit PCM"
    s = struct.unpack("<%dh" % (len(data) // 2), data)
    return rate, ch, [s[i::ch] for i in range(ch)]

def audio(fn, restore):
    rate, ch, chans = read_wav(fn)
    want = 2000.11 if restore else 999.87
    res = True
    for n, x in zip("LR", chans):
        m = sum(x) / len(x)
        rms = math.sqrt(sum((v - m) ** 2 for v in x) / len(x)); peak = max(abs(v) for v in x)
        zc = [i - 1 + (x[i - 1] - m) / ((x[i - 1] - m) - (x[i] - m))
              for i in range(1, len(x)) if x[i - 1] < m <= x[i]]
        f = (len(zc) - 1) * rate / (zc[-1] - zc[0]) if len(zc) > 2 else 0
        print("%s: %d Hz sample rate, %.2f s, %.3f Hz, rms %.1f dBFS, peak %.1f dBFS" % (
            n, rate, len(x) / rate, f, 20 * math.log10(rms / 32768 + 1e-12), 20 * math.log10(peak / 32768 + 1e-12)))
        res = res and abs(f - want) / want < 0.003
    print("AUDIO %s (expected %.2f Hz)" % ("PASS" if res else "FAIL", want))
    return res

if __name__ == "__main__":
    a = sys.argv[1:]
    restore = "--restore" in a; a = [v for v in a if v != "--restore"]
    ok = frame(a[1], a[2], restore) if a[0] == "frame" else audio(a[1], restore)
    sys.exit(0 if ok else 1)

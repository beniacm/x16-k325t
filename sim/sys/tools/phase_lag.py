#!/usr/bin/env python3
"""Find the reference frame that best matches one of our frames (8x8 grid of 80x60-pixel cell means,
reference video/grid8_all_frames.npy, every frame): tells whether an animation runs ahead / behind.
python3 -I phase_lag.py REF_OUT OUR_PPM REF_FRAME_EXPECTED [window]"""
import sys
import numpy as np
from PIL import Image
ref = np.load(f'{sys.argv[1]}/video/grid8_all_frames.npy', mmap_mode='r')
im = np.asarray(Image.open(sys.argv[2]).convert('RGB')).astype(np.float32)
g = im.reshape(8, 60, 8, 80, 3).mean(axis=(1, 3))
c, w = int(sys.argv[3]), int(sys.argv[4]) if len(sys.argv) > 4 else 300
best = sorted((float(np.abs(ref[k].astype(np.float32) - g).mean()), k) for k in range(max(0, c - w), min(len(ref), c + w)))
print(f'{sys.argv[2]}: expected ref frame {c}; best matches ' + ', '.join(f'{k} ({k - c:+d}, |d| {d:.2f})' for d, k in best[:4])
      + f'; at expected: |d| {float(np.abs(ref[c].astype(np.float32) - g).mean()):.2f}')

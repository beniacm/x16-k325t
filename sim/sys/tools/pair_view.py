#!/usr/bin/env python3
"""Side-by-side PNG of a reference scene frame (left) and our frame at the same time (right), plus the
mean absolute pixel difference: python3 -I pair_view.py REF_PNG OUR_PPM OUT_PNG"""
import sys
from PIL import Image, ImageChops, ImageStat
a = Image.open(sys.argv[1]).convert('RGB'); b = Image.open(sys.argv[2]).convert('RGB')
d = ImageStat.Stat(ImageChops.difference(a, b)).mean
w = Image.new('RGB', (1290, 480), (128, 128, 128)); w.paste(a, (0, 0)); w.paste(b, (650, 0))
w.save(sys.argv[3])
print(f'{sys.argv[1].split("/")[-1]} vs {sys.argv[2].split("/")[-1]}: mean |pixel diff| R {d[0]:.2f} G {d[1]:.2f} B {d[2]:.2f}')

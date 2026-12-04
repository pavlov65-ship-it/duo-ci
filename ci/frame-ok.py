#!/usr/bin/env python3
"""frame-ok.py PNG: exit 0 if the screenshot shows an app frame, 1 if it looks blank.

Blank = one flat colour covers most of the picture: an off panel (black) or an empty
home screen (white with a clock). Our toys always draw a textured desk, so they pass.
Uses macOS `sips` to shrink the PNG to a small BMP and reads it with the standard library
(PIL is used instead when present, e.g. on Linux)."""
import collections
import os
import struct
import subprocess
import sys
import tempfile

SIDE = 48
BLANK_SHARE = 0.9


def pixels_sips(path):
    with tempfile.TemporaryDirectory() as tmp:
        bmp = os.path.join(tmp, 'small.bmp')
        subprocess.run(['sips', '-Z', str(SIDE), '-s', 'format', 'bmp', path, '--out', bmp],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        raw = open(bmp, 'rb').read()
    offset = struct.unpack('<I', raw[10:14])[0]
    width, height = struct.unpack('<ii', raw[18:26])
    bits = struct.unpack('<H', raw[28:30])[0]
    step = bits // 8
    stride = (width * step + 3) & ~3
    out = []
    for row in range(abs(height)):
        base = offset + row * stride
        for col in range(width):
            b, g, r = raw[base + col * step: base + col * step + 3]
            out.append((r, g, b))
    return out


def pixels_pil(path):
    from PIL import Image
    image = Image.open(path).convert('RGB')
    image.thumbnail((SIDE, SIDE))
    return list(image.getdata())


def main():
    path = sys.argv[1]
    try:
        pixels = pixels_sips(path)
    except (FileNotFoundError, subprocess.CalledProcessError):
        pixels = pixels_pil(path)
    buckets = collections.Counter((r >> 4, g >> 4, b >> 4) for r, g, b in pixels)
    share = buckets.most_common(1)[0][1] / max(1, len(pixels))
    verdict = 'blank' if share >= BLANK_SHARE else 'ok'
    print(f'  {os.path.basename(path)}: {verdict} (flat share {share:.2f})')
    sys.exit(1 if verdict == 'blank' else 0)


if __name__ == '__main__':
    main()

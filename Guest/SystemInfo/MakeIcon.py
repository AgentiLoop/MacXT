#!/usr/bin/env python3
"""Draw System Info's original 48x48 magnifying-glass TIFF for NeXTSTEP.
Usage: MakeIcon.py SystemInfo.tiff
Uncompressed RGBA with premultiplied alpha, no external dependencies.
"""
import math
import struct
import sys

SIZE = 48
pixels = bytearray()
for y in range(SIZE):
    for x in range(SIZE):
        rgba = [0.0] * 4
        for sy in (0.25, 0.75):
            for sx in (0.25, 0.75):
                px, py = x + sx, y + sy
                along = max(0.0, min(1.0, ((px - 29) + (py - 29)) / 27))
                handle = math.hypot(px - (29 + along * 13.5), py - (29 + along * 13.5))
                radius = math.hypot(px - 19.5, py - 19.5)
                color = None
                if handle < 4.5:
                    color = (0.08, 0.08, 0.10) if handle > 3 else (0.28, 0.30, 0.34)
                if radius < 17:
                    if radius > 15.5:
                        color = (0.08, 0.09, 0.11)
                    elif radius > 12.5:
                        shade = 0.80 if px + py < 39 else 0.43
                        color = (shade, shade, shade + 0.04)
                    elif radius > 11.5:
                        color = (0.12, 0.20, 0.28)
                    else:
                        light = max(0, 1 - radius / 14)
                        color = (0.48 + light * 0.35, 0.70 + light * 0.23, 0.92 + light * 0.08)
                        if math.hypot(px - 16, py - 14) < 3:
                            color = (0.94, 0.98, 1.0)
                if color is not None:
                    for channel in range(3):
                        rgba[channel] += color[channel]
                    rgba[3] += 1
        pixels += bytes(round(value / 4 * 255) for value in rgba)


def entry(tag, kind, count, value):
    return struct.pack('>HHI', tag, kind, count) + (struct.pack('>HH', value, 0) if kind == 3 and count == 1 else struct.pack('>I', value))


entries = 12
bits_offset = 8 + 2 + entries * 12 + 4
pixel_offset = bits_offset + 8
ifd = struct.pack('>H', entries)
ifd += entry(256, 3, 1, SIZE) + entry(257, 3, 1, SIZE)
ifd += entry(258, 3, 4, bits_offset)
ifd += entry(259, 3, 1, 1) + entry(262, 3, 1, 2)
ifd += entry(273, 4, 1, pixel_offset)
ifd += entry(274, 3, 1, 1) + entry(277, 3, 1, 4)
ifd += entry(278, 3, 1, SIZE) + entry(279, 4, 1, len(pixels))
ifd += entry(284, 3, 1, 1) + entry(338, 3, 1, 1)
ifd += struct.pack('>I', 0)
with open(sys.argv[1], 'wb') as output:
    output.write(b'MM' + struct.pack('>HI', 42, 8) + ifd + struct.pack('>4H', 8, 8, 8, 8) + pixels)

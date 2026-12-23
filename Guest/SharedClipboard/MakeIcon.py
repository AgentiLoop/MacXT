#!/usr/bin/env python3
"""Draw Shared Clipboard's original 48x48 TIFF for NeXTSTEP: a clipboard with an arrow each way.
Usage: MakeIcon.py SharedClipboard.tiff
Uncompressed RGBA with premultiplied alpha, no external dependencies.
"""
import struct
import sys

SIZE = 48


def color_at(px, py):
    # The clip at the top.
    if 17 <= px < 31 and 4 <= py < 11:
        edge = px < 18 or px >= 30 or py < 5 or py >= 10
        return ((0.0, 0.0, 0.0) if edge else (0.67, 0.67, 0.67)), 1.0
    # The arrows on the paper: right above, left below.
    for middle, mirrored in ((20, False), (32, True)):
        x = 47 - px if mirrored else px
        if 14 <= x < 26 and abs(py - middle) < 2 or 26 <= x < 34 and abs(py - middle) < (34 - x) * 0.7:
            return ((0.12, 0.20, 0.45) if not mirrored else (0.45, 0.12, 0.12)), 1.0
    # The board, and the paper on it.
    if 7 <= px < 41 and 7 <= py < 45:
        if px < 8 or px >= 40 or py < 8 or py >= 44:
            return (0.0, 0.0, 0.0), 1.0
        if 11 <= px < 37 and 12 <= py < 41:
            return (1.0, 1.0, 1.0), 1.0
        return (0.55, 0.36, 0.18), 1.0
    return None, 0.0


pixels = bytearray()
for y in range(SIZE):
    for x in range(SIZE):
        rgba = [0.0] * 4
        for sy in (0.25, 0.75):
            for sx in (0.25, 0.75):
                color, alpha = color_at(x + sx, y + sy)
                if color is not None:
                    for channel in range(3):
                        rgba[channel] += color[channel] * alpha
                    rgba[3] += alpha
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

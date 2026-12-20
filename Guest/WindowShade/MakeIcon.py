#!/usr/bin/env python3
"""Draw Window Shade's original 48x48 TIFF for NeXTSTEP: a window rolled up into its
title bar, the rest of it drawn as a fading outline below.
Usage: MakeIcon.py WindowShade.tiff
Uncompressed RGBA with premultiplied alpha, no external dependencies.
"""
import struct
import sys

SIZE = 48


def color_at(px, py):
    # The rolled-up window: a black-edged title bar, dark gray, with a light title line
    # and the close button's box at the right.
    if 5 <= px < 43 and 8 <= py < 18:
        if px < 6 or px >= 42 or py < 9 or py >= 17:
            return (0.0, 0.0, 0.0), 1.0
        if 34 <= px < 40 and 10 <= py < 15:
            edge = px < 35 or px >= 39 or py < 11 or py >= 14
            return ((0.0, 0.0, 0.0) if edge else (0.67, 0.67, 0.67)), 1.0
        if 11 <= px < 30 and 12 <= py < 14:
            return (0.92, 0.92, 0.92), 1.0
        return (0.33, 0.33, 0.33), 1.0
    # Where the rest of the window was: a dashed outline that fades downwards.
    if 5 <= px < 43 and 18 <= py < 41:
        fade = 1.0 - (py - 18) / 26
        side = px < 6 or px >= 42
        bottom = py >= 40
        if (side and int(py) % 4 < 2) or (bottom and int(px) % 4 < 2):
            return (0.0, 0.0, 0.0), 0.7 * fade
    # An arrow pointing up, under the middle of the bar.
    if 20 <= py < 36:
        half = (py - 20) * 0.6 if py < 27 else 2.5
        if abs(px - 24) <= half:
            return (0.12, 0.20, 0.45), 1.0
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

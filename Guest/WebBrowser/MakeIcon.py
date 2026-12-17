#!/usr/bin/env python3
"""Draws WebBrowser's icon, a globe, as a 48 by 48 TIFF that NeXTSTEP 3.3 reads:
uncompressed, eight bits each of red, green, blue and (premultiplied) alpha.
Usage: MakeIcon.py WebBrowser.tiff"""
import math, struct, sys

SIZE, CENTER, RADIUS = 48, 23.5, 21.0
pixels = bytearray()
for y in range(SIZE):
    for x in range(SIZE):
        # Four samples a pixel smooth the edges.
        r = g = b = a = 0.0
        for sy in (0.25, 0.75):
            for sx in (0.25, 0.75):
                dx, dy = x + sx - CENTER - 0.5, y + sy - CENTER - 0.5
                d = math.hypot(dx, dy)
                if d > RADIUS:
                    continue
                if d > RADIUS - 1.5:
                    color = (0.0, 0.0, 0.0)  # the outline
                else:
                    # A sphere lit from the upper left, with parallels and meridians.
                    nx, ny = dx / RADIUS, dy / RADIUS
                    nz = math.sqrt(max(0.0, 1 - nx * nx - ny * ny))
                    light = max(0.0, -0.45 * nx - 0.55 * ny + 0.7 * nz)
                    color = (0.10 + 0.25 * light, 0.25 + 0.45 * light, 0.55 + 0.45 * light)
                    latitude = math.degrees(math.asin(max(-1, min(1, ny))))
                    longitude = math.degrees(math.atan2(nx, nz))
                    near = lambda value, step: abs((value + step / 2) % step - step / 2)
                    if near(latitude, 30) < 3.2 or near(longitude, 30) < 4.0 * max(0.35, math.cos(math.radians(latitude))):
                        color = (0.85, 0.92, 1.0)
                r += color[0]; g += color[1]; b += color[2]; a += 1
        pixels += bytes(int(round(v / 4 * 255)) for v in (r, g, b, a))

def entry(tag, kind, count, value):
    return struct.pack('>HHI', tag, kind, count) + (struct.pack('>HH', value, 0) if kind == 3 and count == 1 else struct.pack('>I', value))

entries = 12
data_offset = 8 + 2 + entries * 12 + 4
bits_offset = data_offset
pixel_offset = bits_offset + 8
ifd = struct.pack('>H', entries)
ifd += entry(256, 3, 1, SIZE) + entry(257, 3, 1, SIZE)          # width, height
ifd += entry(258, 3, 4, bits_offset)                             # bits per sample: 8, 8, 8, 8
ifd += entry(259, 3, 1, 1) + entry(262, 3, 1, 2)                 # no compression, RGB
ifd += entry(273, 4, 1, pixel_offset)                            # where the pixels are
ifd += entry(274, 3, 1, 1) + entry(277, 3, 1, 4)                 # top row first, four samples
ifd += entry(278, 3, 1, SIZE) + entry(279, 4, 1, len(pixels))    # one strip
ifd += entry(284, 3, 1, 1)                                       # samples side by side
ifd += entry(338, 3, 1, 1)                                       # the fourth is premultiplied alpha
ifd += struct.pack('>I', 0)
with open(sys.argv[1], 'wb') as output:
    output.write(b'MM' + struct.pack('>HI', 42, 8) + ifd + struct.pack('>4H', 8, 8, 8, 8) + pixels)

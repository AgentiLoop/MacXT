#!/usr/bin/env python3
"""Make Window Shade's original roll-up and roll-down sounds as NeXT .snd files.
Usage: MakeSound.py ShadeUp.snd ShadeDown.snd
A quick window-blind "fwip": noise through a resonant band-pass filter whose centre
frequency sweeps up (rolling up) or down (rolling down), chopped by a fast ratchet like
slats going past, ending in a short click as the blind stops. 16-bit linear mono at 22050 Hz, no external
dependencies; the noise is seeded, so the files come out the same every time.
"""
import math
import struct
import sys

SAMPLE_RATE = 22050
DURATION_SECONDS = 0.15
LOWEST_CENTRE_HZ = 220.0
HIGHEST_CENTRE_HZ = 1400.0
FILTER_DAMPING = 0.22       # smaller rings more
RATCHET_HZ = 90.0           # slats going past
RATCHET_DEPTH = 0.55
CLICK_SECONDS = 0.012
CLICK_HZ = 700.0


def swish(rising):
    sample_count = int(SAMPLE_RATE * DURATION_SECONDS)
    noise_state = 12345
    low_pass = band_pass = 0.0
    samples = []
    for index in range(sample_count):
        progress = index / sample_count
        sweep = progress if rising else 1.0 - progress
        centre_hz = LOWEST_CENTRE_HZ * (HIGHEST_CENTRE_HZ / LOWEST_CENTRE_HZ) ** sweep
        tuning = 2.0 * math.sin(math.pi * centre_hz / SAMPLE_RATE)
        noise_state = (noise_state * 1103515245 + 12345) & 0x7FFFFFFF
        white_noise = noise_state / 0x3FFFFFFF - 1.0
        # A state-variable filter, its band-pass output kept.
        high_pass = white_noise - low_pass - FILTER_DAMPING * band_pass
        band_pass += tuning * high_pass
        low_pass += tuning * band_pass
        # Very quick attack, fall to the end; the ratchet chops it into slats.
        envelope = min(1.0, progress / 0.04) * (1.0 - progress) ** 0.8
        ratchet = 1.0 - RATCHET_DEPTH * (0.5 + 0.5 * math.cos(2 * math.pi * RATCHET_HZ * index / SAMPLE_RATE))
        samples.append(band_pass * envelope * ratchet)
    # The click as the blind stops: a short decaying tone over the tail.
    click_count = int(SAMPLE_RATE * CLICK_SECONDS)
    click_start = sample_count - click_count
    for index in range(click_count):
        time_seconds = index / SAMPLE_RATE
        samples[click_start + index] += 3.0 * math.sin(2 * math.pi * CLICK_HZ * time_seconds) * math.exp(-time_seconds * 600)
    loudest = max(abs(sample) for sample in samples)
    return [round(sample / loudest * 0.7 * 32767) for sample in samples]


def write_snd(path, samples):
    header_bytes = 28                       # 24-byte header and 4 bytes of empty info
    linear_16_bit_format = 3
    with open(path, 'wb') as output:
        output.write(struct.pack('>4sIIIII4s', b'.snd', header_bytes, len(samples) * 2,
                                 linear_16_bit_format, SAMPLE_RATE, 1, b'\0' * 4))
        output.write(struct.pack('>%dh' % len(samples), *samples))


write_snd(sys.argv[1], swish(rising=True))
write_snd(sys.argv[2], swish(rising=False))

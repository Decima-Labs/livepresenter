#!/usr/bin/env python3
"""Reads stereo f32 samples at 48 kHz, as the engine writes walk-in music to LIVEPRESENTER_AUDIO_SINK,
and prints as JSON how loud each named tone is in every 50 ms of it, a whole number of cycles of 440 Hz and 1000 Hz.

usage: tones.py <file> <from byte> <hz> [<hz>...]
"""

import array
import json
import math
import sys

RATE = 48_000
WINDOW = RATE // 20


def level(samples, hz):
    """The amplitude of the tone at hz in samples, by Goertzel's algorithm."""
    coefficient = 2 * math.cos(2 * math.pi * hz / RATE)
    previous = before = 0.0
    for sample in samples:
        previous, before = sample + coefficient * previous - before, previous
    power = previous * previous + before * before - coefficient * previous * before
    return 2 * math.sqrt(max(power, 0.0)) / len(samples)


def main():
    path, start, *tones = sys.argv[1:]
    with open(path, "rb") as file:
        file.seek(int(start))
        raw = file.read()
    raw = raw[: len(raw) - len(raw) % 8]
    stereo = array.array("f")
    stereo.frombytes(raw)
    if sys.byteorder != "little":
        stereo.byteswap()
    mono = [(stereo[i] + stereo[i + 1]) / 2 for i in range(0, len(stereo), 2)]
    windows = []
    for at in range(0, len(mono) - WINDOW + 1, WINDOW):
        chunk = mono[at : at + WINDOW]
        windows.append(
            {
                "ms": at * 1000 // RATE,
                "peak": round(max(abs(s) for s in chunk), 4),
                **{hz: round(level(chunk, float(hz)), 4) for hz in tones},
            }
        )
    json.dump({"seconds": len(mono) / RATE, "windows": windows}, sys.stdout)


main()

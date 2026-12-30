#!/usr/bin/env python3
"""Watches the live video from Play until it has gone round some number of times or ended, and prints as JSON how its
position kept up with the clock and with the sound the engine writes to LIVEPRESENTER_AUDIO_SINK.

usage: video_watch.py <engine home> <sound file> <pass length ms> <times round, 0 for until it ends>

start_ms is how long the video plays before its position moves. From then on, off_ms is how far the position strays from
the clock, sound_off_ms how far it strays from the sound, and still_ms the longest it stood still. Start it before the
video plays.
"""

import http.client
import json
import os
import sys
import time

home, sink, length, rounds = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
with open(os.path.join(home, "engine.json")) as f:
    engine = http.client.HTTPConnection("127.0.0.1", json.load(f)["port"], timeout=10)
with open(os.path.join(home, "api-token")) as f:
    headers = {"Authorization": "Bearer " + f.read().strip()}
samples = []
wraps = 0
last = changed = started = None
still = 0
give_up = time.monotonic() + 30 + length * (rounds + 1) / 1000
while time.monotonic() < give_up:
    engine.request("GET", "/v1/live", headers=headers)
    video = json.loads(engine.getresponse().read()).get("video") or {}
    now = time.monotonic() * 1000
    heard = os.path.getsize(sink) / 384 if os.path.exists(sink) else 0
    if video.get("playing") and video["position_ms"] != last:
        if started is None:
            started = now
        else:
            still = max(still, now - changed) if samples else 0
            wraps += video["position_ms"] < last - length / 2
            samples.append((now, wraps * length + video["position_ms"], heard))
        last, changed = video["position_ms"], now
    if samples and (wraps >= rounds > 0 or not video.get("playing")):
        break
    time.sleep(0.008)


def strays(name):
    gaps = [sample[name] - sample[1] for sample in samples]
    return round(max(gaps) - min(gaps))


print(json.dumps({
    "wraps": wraps,
    "start_ms": round(samples[0][0] - started),
    "lasted_ms": round(now - samples[0][0]),
    "heard_ms": round(heard - samples[0][2]),
    "off_ms": strays(0),
    "sound_off_ms": strays(2),
    "still_ms": round(still),
} if samples else {"wraps": 0, "never": "played"}))

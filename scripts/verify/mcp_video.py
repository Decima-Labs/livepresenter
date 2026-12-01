#!/usr/bin/env python3
"""Checks media-video.sh's MCP replies: the three video tools are listed, and play, pause and
stop each answer with the live state they left. Prints ok, or what it got."""

import json
import sys

replies = {}
for name in sys.argv[1:]:
    with open(name) as file:
        for line in file:
            if line.strip():
                reply = json.loads(line)
                replies[reply.get("id")] = reply


def state(i):
    result = replies.get(i, {}).get("result", {})
    if result.get("isError"):
        return None
    if isinstance(result.get("structuredContent"), dict):
        return result["structuredContent"]
    for item in result.get("content", []):
        try:
            return json.loads(item["text"])
        except (KeyError, ValueError):
            pass
    return None


tools = {tool["name"] for tool in replies.get(1, {}).get("result", {}).get("tools", [])}
play, pause, stop = state(2), state(3), state(4)
fine = (
    {"live_play", "live_pause", "live_stop"} <= tools
    and bool(play) and play.get("video", {}).get("playing") is True
    and bool(pause) and pause.get("video", {}).get("playing") is False
    and pause.get("video", {}).get("position_ms", 0) > 0
    and bool(stop) and stop.get("video") == {"playing": False, "position_ms": 0}
)
print("ok" if fine else json.dumps({"tools": sorted(tools), "replies": replies})[:600])

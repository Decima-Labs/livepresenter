#!/usr/bin/env python3
"""Summarises an app-service-soak run's evidence folder as JSON: memory per process at the start, the end and its
peak, and its growth an hour fitted over the run's second half; CPU as cores used, on average and at the 95th
percentile of 10-second samples; held recording frames; Next's latency to the engine and to the audience picture by
what went up; the phone's polls; and the recovery times. `faults` lists each budget the run broke, which the loop fails on;
growth is judged only over a run of an hour or more, as a shorter one's second half is too short to fit."""

import json
import statistics
import sys
from pathlib import Path


def slope_mb_h(rows: list[tuple[float, float]]) -> float | None:
    if len(rows) < 3:
        return None
    mt = sum(t for t, _ in rows) / len(rows)
    my = sum(v for _, v in rows) / len(rows)
    den = sum((t - mt) ** 2 for t, _ in rows)
    return round(sum((t - mt) * (v - my) for t, v in rows) / den * 3600 / 1024, 1) if den else None


def pct(values: list[float], p: float) -> float | None:
    if not values:
        return None
    values = sorted(values)
    return values[min(len(values) - 1, int(round(p / 100 * (len(values) - 1))))]


def memory(samples: list[dict], key: str, pid_key: str | None) -> dict:
    rows = [(s["s"], s[key]) for s in samples if s[key] > 0]
    if not rows:
        return {}
    end = rows[-1][0]
    half = [(t, v) for t, v in rows if t >= end / 2]
    # A kill restarts a process; growth is fitted only over the last stretch one process ran.
    if pid_key:
        last = samples[-1][pid_key]
        half = [(s["s"], s[key]) for s in samples if s[key] > 0 and s[pid_key] == last and s["s"] >= end / 2]
    return {"start_mb": round(rows[0][1] / 1024), "end_mb": round(rows[-1][1] / 1024),
            "peak_mb": round(max(v for _, v in rows) / 1024), "second_half_mb_per_h": slope_mb_h(half)}


def cpu(samples: list[dict], keys: list[str]) -> dict:
    cores = []
    for a, b in zip(samples, samples[1:]):
        dt = b["s"] - a["s"]
        used = sum(b[k] - a[k] for k in keys)
        if dt > 0 and used >= 0:
            cores.append(used / dt)
    return {"mean_cores": round(statistics.mean(cores), 2) if cores else None,
            "p95_cores": round(pct(cores, 95), 2) if cores else None,
            "max_cores": round(max(cores), 2) if cores else None}


# What a service on a laptop can afford: memory that grows less than 100 MB an hour once warm, no Next lost, an audience
# picture that follows each Next within a second in every quarter of the run, a recording that never stops, and an engine
# or app back on the same slide within 5 seconds of a crash.
GROWTH_MB_H = 100
ENGINE_PEAK_MB = 1024
BACK_MS = 5000
PHONE_MISSES = 3
SCREEN_MS = 1000
UNCHANGED_SHARE = 0.05


def faults(out: dict) -> list[str]:
    found = []
    if out["minutes"] >= 60:
        for name, mem in out["memory"].items():
            rate = mem.get("second_half_mb_per_h")
            if rate is not None and rate > GROWTH_MB_H:
                found.append(f"the {name.replace('_', ' ')} grew {rate} MB an hour over the second half (budget {GROWTH_MB_H})")
    peak = out["memory"]["engine"].get("peak_mb")
    if peak is not None and peak > ENGINE_PEAK_MB:
        found.append(f"the engine peaked at {peak} MB (budget {ENGINE_PEAK_MB})")
    nxt = out["next"]
    if nxt["errors"] or nxt["chunk_errors"]:
        found.append(f"Next failed {nxt['errors']} times: {nxt['first_errors'] or nxt['chunk_errors']}")
    if not nxt["steps"]:
        found.append("no Next was pressed")
    frozen = sum(kind["screen_unchanged"] for kind in nxt["by_kind"].values())
    if frozen > nxt["steps"] * UNCHANGED_SHARE:
        found.append(f"the audience picture never changed after {frozen} of {nxt['steps']} Nexts (budget {UNCHANGED_SHARE:.0%})")
    slowest = max((ms for ms in nxt.get("screen_p95_by_quarter_ms", []) if ms is not None), default=0)
    if slowest > SCREEN_MS:
        found.append(f"the audience picture took {slowest} ms to follow Next in one quarter of the run (budget {SCREEN_MS})")
    if out["recording"]["samples_not_recording"]:
        found.append(f"the recording was off for {out['recording']['samples_not_recording']} samples")
    if out["phone"]["not_ok"] > PHONE_MISSES:
        found.append(f"the phone missed {out['phone']['not_ok']} polls (budget {PHONE_MISSES})")
    events = {e["event"]: e for e in out["recovery"]}
    for event, key in (("engine-kill", "same_slide_ms"), ("app-kill", "live_ms")):
        took = events.get(event, {}).get(key)
        if took is None or took > BACK_MS:
            found.append(f"after the {event.replace('-', ' ')} the live slide took {took} ms to come back (budget {BACK_MS})")
    if events.get("engine-kill", {}).get("recording_after") is not True:
        found.append("the recording didn't carry on after the engine kill")
    if events.get("app-kill", {}).get("engine_kept") is not True:
        found.append("the engine didn't run on through the app kill")
    return found


def main() -> None:
    ev = Path(sys.argv[1])
    lines = (ev / "samples.txt").read_text().splitlines()
    head = lines[0].split()
    samples = []
    for line in lines[1:]:
        cells = dict(zip(head, line.split()))
        row = {}
        for k, v in cells.items():
            try:
                row[k] = float(v)
            except ValueError:
                row[k] = v
        samples.append(row)
    out = {"minutes": round(samples[-1]["s"] / 60, 1) if samples else 0, "samples": len(samples)}
    out["memory"] = {"engine": memory(samples, "engine_kb", "engine_pid"), "app": memory(samples, "app_kb", None),
                     "web_view": memory(samples, "web_kb", None)}
    out["cpu"] = {name: cpu(samples, keys) for name, keys in
                  (("engine", ["engine_cpu"]), ("app", ["app_cpu"]), ("web_view", ["web_cpu"]),
                   ("together", ["engine_cpu", "app_cpu", "web_cpu"]))}
    held = [s["held"] for s in samples if isinstance(s.get("held"), float) and s["held"] >= 0]
    rec = ev / "recovery.jsonl"
    out["recovery"] = [json.loads(line) for line in rec.read_text().splitlines()] if rec.exists() else []
    # The recording is off while the app starts a killed engine again, which the budget for coming back judges. A
    # sample keeps whole seconds, so one a second either side of that gap may be inside it.
    gaps = [(e["killed_s"] - 1, e["killed_s"] + min(e["same_slide_ms"], BACK_MS) / 1000 + 1) for e in out["recovery"] if "killed_s" in e]
    out["recording"] = {"frames_held_last": held[-1] if held else None, "frames_held_max": max(held) if held else None,
                        "samples_not_recording": sum(1 for s in samples if s.get("held") == -1.0
                                                     and not any(a <= s["s"] <= b for a, b in gaps))}
    fds = [(s["s"], s["engine_fds"]) for s in samples if isinstance(s.get("engine_fds"), float)]
    threads = [(s["s"], s["engine_threads"]) for s in samples if isinstance(s.get("engine_threads"), float)]
    out["engine_files"] = {"first": fds[0][1] if fds else None, "last": fds[-1][1] if fds else None,
                           "max": max(v for _, v in fds) if fds else None}
    out["engine_threads"] = {"first": threads[0][1] if threads else None, "last": threads[-1][1] if threads else None,
                             "max": max(v for _, v in threads) if threads else None}

    steps, errors, chunk_errors = [], [], []
    for line in (ev / "steps.jsonl").read_text().splitlines():
        chunk = json.loads(line)
        if chunk.get("error"):
            chunk_errors.append(chunk["error"][:200])
        for row in chunk.get("rows") or []:
            (errors if row[1] == "error" else steps).append(row)
    by_kind: dict[str, dict] = {}
    for kind in sorted({r[2] for r in steps}):
        rows = [r for r in steps if r[2] == kind]
        took = [r[4] for r in rows]
        seen = [r[5] for r in rows if r[5] is not None]
        by_kind[kind] = {"steps": len(rows), "engine_p50_ms": pct(took, 50), "engine_p95_ms": pct(took, 95),
                         "engine_max_ms": max(took), "screen_p50_ms": pct(seen, 50), "screen_p95_ms": pct(seen, 95),
                         "screen_max_ms": max(seen) if seen else None, "screen_unchanged": len(rows) - len(seen),
                         "picture_fetch_p50_ms": pct([r[6] for r in rows if len(r) > 6], 50)}
    out["next"] = {"steps": len(steps), "errors": len(errors), "first_errors": [e[2] for e in errors[:5]],
                   "chunk_errors": chunk_errors[:5], "rounds": sum(1 for r in steps if r[1] == "round"), "by_kind": by_kind}
    # Latency over time: the 95th percentile of the screen latency for songs in each quarter of the run.
    songs = [r for r in steps if r[2] == "text" and r[5] is not None] or [r for r in steps if r[5] is not None]
    if songs:
        t0, t1 = songs[0][0], songs[-1][0]
        span = max(1, (t1 - t0) / 4)
        out["next"]["screen_p95_by_quarter_ms"] = [pct([r[5] for r in songs if q * span <= r[0] - t0 < (q + 1) * span or (q == 3 and r[0] == t1)], 95)
                                                   for q in range(4)]
    phone = [line.split() for line in (ev / "phone.txt").read_text().splitlines()] if (ev / "phone.txt").exists() else []
    times = [float(p[3]) * 1000 for p in phone if len(p) >= 4 and p[2] == "200"]
    out["phone"] = {"polls": len(phone), "not_ok": sum(1 for p in phone if len(p) < 4 or p[2] not in ("200", "204")),
                    "codes": sorted({p[2] for p in phone if len(p) >= 3}), "p50_ms": pct(times, 50),
                    "p95_ms": pct(times, 95), "max_ms": max(times) if times else None}
    out["faults"] = faults(out)
    print(json.dumps(out, indent=2))


if __name__ == "__main__":
    main()

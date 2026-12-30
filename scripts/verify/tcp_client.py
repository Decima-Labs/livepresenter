#!/usr/bin/env python3
import json
import socket
import sys

port = int(sys.argv[1])
token = sys.argv[2]


def ask(line, wait=2):
    sock = socket.create_connection(("127.0.0.1", port), wait)
    sock.sendall(line if line.endswith(b"\n") else line + b"\n")
    sock.settimeout(wait)
    data = b""
    try:
        while not data.endswith(b"\n"):
            chunk = sock.recv(4096)
            if not chunk:
                break
            data += chunk
    except OSError:
        pass
    sock.close()
    return data


health = ask(json.dumps({"method": "GET", "path": "/v1/health", "token": token}).encode())
print("health", json.loads(health).get("status") if health else "none")
denied = ask(json.dumps({"method": "GET", "path": "/v1/live"}).encode())
print("no-token", json.loads(denied).get("status") if denied else "none")
shown = ask(json.dumps({"method": "POST", "path": "/v1/live/show-text", "token": token, "body": {"text": "TCP control"}}).encode())
print("show-text", json.loads(shown).get("status") if shown else "none")
live = ask(json.dumps({"method": "GET", "path": "/v1/live", "token": token}).encode())
body = json.loads(live).get("body") if live else {}
print("live-text", (body.get("live") or {}).get("text") if isinstance(body, dict) else "none")
long = ask(b"{" + b"a" * 70000 + b"}\n")
print("too-long refused" if b"too long" in long or long == b"" else f"too-long {long!r}")
held = []
for _ in range(8):
    sock = socket.create_connection(("127.0.0.1", port), 2)
    held.append(sock)
try:
    extra = socket.create_connection(("127.0.0.1", port), 1)
    extra.settimeout(1)
    extra.sendall(b'{"method":"GET","path":"/v1/health"}\n')
    got = extra.recv(100)
    print("ninth refused" if not got else "ninth accepted")
    extra.close()
except OSError:
    print("ninth refused")
for sock in held:
    sock.close()

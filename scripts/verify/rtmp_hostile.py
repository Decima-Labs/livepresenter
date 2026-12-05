#!/usr/bin/env python3
"""An RTMP server on loopback that misbehaves one way, for stream-hostile.sh. It prints one JSON line
per event, naming each stream key it sees by its label, never quoting it.

usage: rtmp_hostile.py <port> <keys file> <mode>

<keys file> holds label=key lines. Modes:
  drip     sends the handshake's last 6 bytes one every 4 s, so setting up takes 24 s
  drop     takes the stream, then drops the connection at once
  echo     refuses the publish, quoting the first key in capitals and percent-encoded, with a forged
           log line and terminal escapes in its words and its code
  take     takes the stream and keeps reading
"""

import json
import socket
import struct
import sys
import threading
import time

port, keys_file, mode = int(sys.argv[1]), sys.argv[2], sys.argv[3]
keys = dict(line.strip().split("=", 1) for line in open(keys_file) if "=" in line)
lock = threading.Lock()


def say(conn, event, **more):
    with lock:
        print(json.dumps({"t": round(time.time(), 3), "conn": conn, "event": event, **more}), flush=True)


def amf(value):
    if value is None:
        return b"\x05"
    if isinstance(value, (int, float)):
        return b"\x00" + struct.pack(">d", float(value))
    if isinstance(value, str):
        return b"\x02" + struct.pack(">H", len(value.encode())) + value.encode()
    return b"\x03" + b"".join(struct.pack(">H", len(k)) + k.encode() + amf(v) for k, v in value.items()) + b"\x00\x00\x09"


def message(stream, *values):
    body = b"".join(amf(v) for v in values)
    out = b"\x03\x00\x00\x00" + struct.pack(">I", len(body))[1:] + b"\x14" + struct.pack("<I", stream)
    for at in range(0, len(body), 128):
        out += (b"\xc3" if at else b"") + body[at:at + 128]
    return out


def exactly(sock, n):
    got = b""
    while len(got) < n:
        more = sock.recv(n - len(got))
        if not more:
            raise EOFError
        got += more
    return got


def serve(sock, conn):
    seen, buf, stage = set(), b"", 0
    try:
        sock.settimeout(120)
        say(conn, "accepted")
        reply = b"\x03" + bytes(1536) + exactly(sock, 1537)[1:]
        if mode == "drip":
            sock.sendall(reply[:-6])
            for byte in reply[-6:]:
                time.sleep(4)
                sock.sendall(bytes([byte]))
        else:
            sock.sendall(reply)
        exactly(sock, 1536)
        while True:
            more = sock.recv(65536)
            if not more:
                say(conn, "closed")
                return
            buf = (buf + more)[-131072:]
            for label, key in keys.items():
                if label not in seen and key.encode() in buf:
                    seen.add(label)
                    say(conn, "key", label=label)
            if stage == 0 and b"\x00\x07connect" in buf:
                stage = 1
                sock.sendall(message(0, "_result", 1, None, {"level": "status", "code": "NetConnection.Connect.Success"}))
            if stage == 1 and b"\x00\x0ccreateStream" in buf:
                stage = 2
                sock.sendall(message(0, "_result", 4, None, 1))
            if stage == 2 and b"\x00\x07publish" in buf:
                stage = 3
                if mode == "echo":
                    key = next(iter(keys.values()))
                    quoted = "".join("%%%02x" % b for b in key.encode())
                    words = f"stream {key.upper()} or {quoted} refused\nFORGED log line \x1b[31m"
                    sock.sendall(message(1, "onStatus", 0, None, {"level": "error", "code": f"NetStream.Publish.BadName\nFORGED\x1b[0m{key}", "description": words}))
                    say(conn, "refused")
                    time.sleep(1)
                    return
                sock.sendall(message(1, "onStatus", 0, None, {"level": "status", "code": "NetStream.Publish.Start"}))
                say(conn, "publishing")
                if mode == "drop":
                    sock.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
                    return
    except (OSError, EOFError) as error:
        say(conn, "closed", why=type(error).__name__)
    finally:
        sock.close()


listener = socket.socket()
listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
listener.bind(("127.0.0.1", port))
listener.listen(16)
count = 0
while True:
    client, _ = listener.accept()
    count += 1
    threading.Thread(target=serve, args=(client, count), daemon=True).start()

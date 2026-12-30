#!/usr/bin/env python3
"""Companion's ProPresenter connection, made up: opens ws://127.0.0.1:<port>/remote as the module does,
sends each argument as one text message in order, then closes and waits for the engine to close too, so
every message has been acted on by the time it quits. It prints each message the engine sends, one JSON
per line, and `closed` once the engine closes. A refused handshake prints `refused <status>` and the
body, and exits 3.

  propresenter_client.py <port> [--host <ip>] [--origin <url>] [--ping] [--idle] [--stay] [--mute] [--after <file>] [--then <file> <message>] <message>...

--host connects to that address of this Mac instead of 127.0.0.1, as a computer on the network does;
--ping sends a WebSocket ping before the messages, as a keepalive can; --idle sends nothing, prints `open`
once the WebSocket opens and waits for the engine to close it, as a computer without a key can;
--stay sends the messages and then waits for the engine to close, as a connection left open does; --after
prints `open` once the WebSocket opens and waits for <file> to exist before sending, as a slow sign-in does; --then
sends the messages, waits for <file> to exist, sends its own message and closes, as a button pressed after a quiet
stretch does. It answers the engine's pings, as Companion's WebSocket does by itself, unless --mute is given, as a
computer that dropped off the network can't.
"""

import base64
import os
import socket
import struct
import sys
import threading
import time

args = sys.argv[1:]
port = int(args.pop(0))
host = "127.0.0.1"
origin = None
ping = idle = False
stay = mute = False
after = then = None
while args[:1] in (["--host"], ["--origin"], ["--ping"], ["--idle"], ["--stay"], ["--mute"], ["--after"], ["--then"]):
    flag = args.pop(0)
    if flag == "--host":
        host = args.pop(0)
    elif flag == "--origin":
        origin = args.pop(0)
    elif flag == "--ping":
        ping = True
    elif flag == "--stay":
        stay = True
    elif flag == "--after":
        after = args.pop(0)
    elif flag == "--mute":
        mute = True
    elif flag == "--then":
        then = (args.pop(0), args.pop(0))
    else:
        idle = True

sock = socket.create_connection((host, port), timeout=None if stay or after or then else 15 if idle else 10)
key = base64.b64encode(os.urandom(16)).decode()
head = (
    f"GET /remote HTTP/1.1\r\nHost: {host}:{port}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
    f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n"
)
if origin:
    head += f"Origin: {origin}\r\n"
sock.sendall((head + "\r\n").encode())

reply = b""
while b"\r\n\r\n" not in reply:
    chunk = sock.recv(4096)
    if not chunk:
        break
    reply += chunk
status_line, _, rest = reply.partition(b"\r\n")
status = status_line.split(b" ")[1].decode() if status_line.count(b" ") >= 1 else "none"
if status != "101":
    headers, _, body = rest.partition(b"\r\n\r\n")
    length = next((int(line.split(b":", 1)[1]) for line in headers.split(b"\r\n") if line.lower().startswith(b"content-length:")), 0)
    while len(body) < length:
        try:
            chunk = sock.recv(4096)
        except OSError:
            break
        if not chunk:
            break
        body += chunk
    print(f"refused {status} {body[:300].decode(errors='replace')}")
    sys.exit(3)
pending = rest.partition(b"\r\n\r\n")[2]


closed = False


# send: sends one frame, unless the engine has closed the connection, as it does once it refuses a message; on a busy
# Mac that can come before the client has sent the rest, and what the engine said before it closed is still to read.
def send(opcode, payload):
    global closed
    if closed:
        return
    mask = os.urandom(4)
    size = len(payload)
    if size < 126:
        frame = struct.pack("!BB", 0x80 | opcode, 0x80 | size)
    elif size < 65536:
        frame = struct.pack("!BBH", 0x80 | opcode, 0x80 | 126, size)
    else:
        frame = struct.pack("!BBQ", 0x80 | opcode, 0x80 | 127, size)
    try:
        sock.sendall(frame + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(payload)))
    except (BrokenPipeError, ConnectionResetError):
        closed = True


def take(count):
    global pending
    while len(pending) < count:
        chunk = sock.recv(65536)
        if not chunk:
            raise EOFError
        pending += chunk
    taken, pending = pending[:count], pending[count:]
    return taken


def frames():
    while True:
        first, second = take(2)
        size = second & 0x7F
        if size == 126:
            size = struct.unpack("!H", take(2))[0]
        elif size == 127:
            size = struct.unpack("!Q", take(8))[0]
        yield first & 0x0F, take(size)


if idle:
    print("open", flush=True)
    try:
        for opcode, _ in frames():
            if opcode == 0x8:
                break
    except (EOFError, OSError):
        pass
    print("closed")
    sys.exit(0)
if after:
    print("open", flush=True)
    while not os.path.exists(after):
        time.sleep(0.05)
if ping:
    send(0x9, b"still there")
for message in args:
    send(0x1, message.encode())


def press_later():
    while not os.path.exists(then[0]):
        time.sleep(0.05)
    send(0x1, then[1].encode())
    send(0x8, b"")


if then:
    threading.Thread(target=press_later, daemon=True).start()
elif not stay:
    send(0x8, b"")
try:
    for opcode, payload in frames():
        if opcode == 0x1:
            print(payload.decode(), flush=True)
        elif opcode == 0x9 and not mute:
            send(0xA, payload)
        elif opcode == 0x8:
            break
except (EOFError, OSError):
    pass
print("closed")

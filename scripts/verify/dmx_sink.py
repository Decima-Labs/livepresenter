#!/usr/bin/env python3
import socket
import sys

port = int(sys.argv[1])
log = sys.argv[2]
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.bind(("127.0.0.1", port))
print("ready", flush=True)
while True:
    data, _ = sock.recvfrom(2048)
    line = None
    if data.startswith(b"Art-Net\0") and len(data) >= 18:
        universe = data[14] | (data[15] << 8)
        frame = data[18:]
        for i, value in enumerate(frame, 1):
            if value:
                line = (line + "\n" if line else "") + f"artnet {universe} {i} {value}"
    elif b"ASC-E1.17" in data[:16] and len(data) >= 126:
        universe = int.from_bytes(data[113:115], "big")
        frame = data[126:]
        for i, value in enumerate(frame, 1):
            if value:
                line = (line + "\n" if line else "") + f"sacn {universe} {i} {value}"
    if line:
        with open(log, "a", encoding="utf-8") as out:
            out.write(line + "\n")

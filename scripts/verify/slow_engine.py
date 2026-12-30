#!/usr/bin/env python3
"""Stands in front of a running engine as a second engine home whose reads of the live state can be
made slow, or answered as another version of the engine might, so a loop can check what a client does.

usage: slow_engine.py <engine home> <proxy home> <delay seconds>

While <proxy home>/slow exists, each GET /v1/live, or each "METHOD /path" the file lists when it
isn't empty, is fetched from the engine at once and answered after the delay, and
<proxy home>/reading exists while one is held. While <proxy home>/fail exists, each GET /v1/live is
answered 500 with a problem body instead, as an engine whose state read broke would. While
<proxy home>/newer exists, each GET /v1/live is answered with a live state no version yet knows.
Runs until killed.
"""

import fcntl
import http.client
import http.server
import json
import os
import re
import shutil
import sys
import threading
import time

engine_home, home, delay = sys.argv[1], sys.argv[2], float(sys.argv[3])
with open(os.path.join(engine_home, "engine.json")) as f:
    engine = json.load(f)
upstream = engine["port"]
held = 0
held_lock = threading.Lock()
ROUTE = re.compile(r"/v1/[A-Za-z0-9._~/%-]*(\?[A-Za-z0-9._~%=&+,-]*)?")
TYPES = {
    "application/json": "application/json",
    "application/problem+json": "application/problem+json",
    "image/png": "image/png",
    "application/zip": "application/zip",
}


def slow_routes():
    try:
        with open(os.path.join(home, "slow")) as f:
            return f.read().splitlines() or ["GET /v1/live"]
    except FileNotFoundError:
        return []


class Proxy(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def forward(self):
        if not ROUTE.fullmatch(self.path):
            self.send_error(400, "not an engine route")
            return
        if self.command == "GET" and self.path == "/v1/live" and os.path.exists(os.path.join(home, "fail")):
            data = json.dumps({"title": "the state read failed", "status": 500}).encode()
            self.send_response(500)
            self.send_header("Content-Type", "application/problem+json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        conn = http.client.HTTPConnection("127.0.0.1", upstream, timeout=10)
        headers = {k: v for k, v in self.headers.items() if k.lower() in ("authorization", "content-type")}
        conn.request(self.command, self.path, body=body or None, headers=headers)
        answer = conn.getresponse()
        data = answer.read()
        if f"{self.command} {self.path}" in slow_routes():
            self.hold()
        if self.path == "/v1/live" and os.path.exists(os.path.join(home, "newer")):
            data = b'{"live":{"type":"hologram"}}'
        self.send_response(answer.status)
        kind = answer.getheader("Content-Type")
        if kind in TYPES:
            self.send_header("Content-Type", TYPES[kind])
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def hold(self):
        global held
        reading = os.path.join(home, "reading")
        with held_lock:
            held += 1
            open(reading, "w").close()
        time.sleep(delay)
        with held_lock:
            held -= 1
            if held == 0:
                os.remove(reading)

    do_GET = forward
    do_POST = forward
    do_DELETE = forward


class Server(http.server.ThreadingHTTPServer):
    # The default queue of 5 cuts off callers that arrive together, which the engine's doesn't.
    request_queue_size = 128


server = Server(("127.0.0.1", 0), Proxy)
os.makedirs(home, exist_ok=True)
lock = open(os.path.join(home, "engine.lock"), "w")
fcntl.flock(lock, fcntl.LOCK_EX)
shutil.copyfile(os.path.join(engine_home, "api-token"), os.path.join(home, "api-token"))
os.chmod(os.path.join(home, "api-token"), 0o600)
with open(os.path.join(home, "engine.json"), "w") as f:
    json.dump({**engine, "port": server.server_address[1], "pid": os.getpid()}, f)
server.serve_forever()

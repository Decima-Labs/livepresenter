#!/usr/bin/env python3
import http.client
import http.server


class Probe(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        conn = http.client.HTTPConnection(self.headers.get("X-Host", "127.0.0.1"), 80)
        conn.request("GET", self.path)
        self.send_response(200)
        self.send_header("X-Echo", self.headers.get("X-Echo", ""))
        self.end_headers()


http.server.HTTPServer(("127.0.0.1", 0), Probe).serve_forever()

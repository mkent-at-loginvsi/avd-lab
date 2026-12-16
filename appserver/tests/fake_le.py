"""Fake Login Enterprise appliance for tests: answers every GET with {"ok": true} and appends the
Authorization header it received (or "-") to the file given as argv[2]. Usage: fake_le.py <port> <outfile>"""
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

port, out = int(sys.argv[1]), sys.argv[2]

class H(BaseHTTPRequestHandler):
    def do_GET(self):
        with open(out, "a") as f:
            f.write((self.headers.get("Authorization") or "-") + "\n")
        body = json.dumps({"ok": True}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *a):
        pass

HTTPServer(("127.0.0.1", port), H).serve_forever()

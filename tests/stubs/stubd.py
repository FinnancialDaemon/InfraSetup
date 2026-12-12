#!/usr/bin/env python3
"""Stub daemon for tests/test_macos.sh: stands in for eventhub, datafeeder ... (never a real service). argv: NAME-OF-EXECUTABLE ARGS...
GET /v1/health -> {"status": "ready"}; every other route without an Authorization header -> 401; PUT/PATCH/DELETE -> 405.
STUBD_STATUS=word changes the health word (a fresh Screener says no_active_profile). Misbehaviour on request (env, to test the smoke script): STUB_BAD_BIND=1 binds 0.0.0.0, STUB_BAD_AUTH=1 answers 200 to a token-less read, STUB_BAD_WRITE=1 answers 200 to DELETE."""
import json, os, sys, time
from http.server import BaseHTTPRequestHandler, HTTPServer

name = os.path.basename(sys.argv[1]); args = sys.argv[2:]
PORTS = {"eventhub": "EVENTS_PORT", "datafeeder": "DATA_PORT", "newsfeeder": "NEWS_PORT", "screener": "SCREENER_PORT", "registrar": "HUB_PORT",
         "predictor": "PREDICTOR_PORT", "desk": "DESK_PORT"}
env = PORTS.get(name)
if name == "eventhub" and "local" in args: env = "LOCAL_HUB_PORT"
if name == "finnproxy" or env is None:
    time.sleep(3600); sys.exit(0)
if name == "registrar" and "hub" not in args:
    sys.exit(0)
port = int(os.environ[env])


class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, code, body=b""):
        self.send_response(code); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_GET(self):
        if self.path == "/v1/health": return self.send(200, json.dumps(dict({"status": os.environ.get("STUBD_STATUS", "ready")}, **({"healthy": True} if os.environ.get("STUBD_HEALTHY") else {}))).encode())
        if os.environ.get("STUB_BAD_AUTH") == "1": return self.send(200, b"{}")
        self.send(401 if "Authorization" not in self.headers else 200)
    def do_POST(self): self.send(401)
    def _w(self):
        if os.environ.get("STUB_BAD_WRITE") == "1": return self.send(200, b"{}")
        self.send(405)
    do_PUT = do_PATCH = do_DELETE = _w


HTTPServer(("0.0.0.0" if os.environ.get("STUB_BAD_BIND") == "1" else "127.0.0.1", port), H).serve_forever()

"""Tiny demo app: one page and a /healthz endpoint. Standard library only."""

import json
import os
import platform
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(os.environ.get("PORT", "8080"))
VERSION = os.environ.get("APP_VERSION", "dev")
STARTED = datetime.now(timezone.utc).isoformat(timespec="seconds")

PAGE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Deployed with oci-deploy-kit</title>
<style>
  body{{font:16px/1.5 system-ui,sans-serif;max-width:40rem;margin:4rem auto;padding:0 1rem;color:#222}}
  code{{background:#f2f2f2;padding:.1rem .3rem;border-radius:4px}}
</style></head><body>
<h1>It's live. - V2</h1>
<h2>I am deploying the version 2</h2>
<p>This page went from <code>git push</code> to HTTPS without anyone touching the server.</p>
<p>Version <code>{version}</code> on <code>{arch}</code>, started {started}.</p>
</body></html>"""


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, body, ctype):
        data = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/healthz":
            self._send(200, json.dumps({"status": "ok", "version": VERSION}), "application/json")
        elif self.path == "/":
            html = PAGE.format(version=VERSION, arch=platform.machine(), started=STARTED)
            self._send(200, html, "text/html; charset=utf-8")
        else:
            self._send(404, "not found\n", "text/plain")

    def log_message(self, fmt, *args):
        print(f"{self.address_string()} {fmt % args}", flush=True)


if __name__ == "__main__":
    print(f"listening on :{PORT}", flush=True)
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()

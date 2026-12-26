#!/usr/bin/env python3
"""The real git server side (git http-backend) with a token check, for tests. /alt/... redirects to /..."""
import argparse, base64, os, subprocess
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

p = argparse.ArgumentParser(description=__doc__)
p.add_argument("--root", required=True)
p.add_argument("--port", type=int, default=18082)
p.add_argument("--token", default="geheim")
a = p.parse_args()
AUTH = "Basic " + base64.b64encode(f"x-access-token:{a.token}".encode()).decode()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *x): pass

    def serve(self):
        url = urlsplit(self.path)
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length)
        if url.path.startswith("/alt/"): return self.answer(307, {"Location": self.path[4:]})
        if self.headers.get("Authorization") != AUTH: return self.answer(401, {"WWW-Authenticate": 'Basic realm="git"'})
        env = {**os.environ, "GIT_PROJECT_ROOT": a.root, "GIT_HTTP_EXPORT_ALL": "1", "PATH_INFO": url.path, "QUERY_STRING": url.query, "REMOTE_USER": "test",
               "REQUEST_METHOD": self.command, "CONTENT_TYPE": self.headers.get("Content-Type", ""), "CONTENT_LENGTH": str(length)}
        if self.headers.get("Content-Encoding"): env["HTTP_CONTENT_ENCODING"] = self.headers["Content-Encoding"]
        head, _, data = subprocess.run(["git", "http-backend"], input=body, env=env, capture_output=True).stdout.partition(b"\r\n\r\n")
        headers = dict(l.split(": ", 1) for l in head.decode().split("\r\n") if ": " in l)
        self.answer(int(headers.pop("Status", "200").split()[0]), headers, data)
    do_GET = do_POST = serve

    def answer(self, status, headers, data=b""):
        self.send_response(status)
        for k, v in headers.items(): self.send_header(k, v)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


ThreadingHTTPServer(("127.0.0.1", a.port), Handler).serve_forever()

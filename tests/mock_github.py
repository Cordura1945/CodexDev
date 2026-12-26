#!/usr/bin/env python3
"""Stand-in for GitHub: its REST API under /api, real git repositories next to it, and a storage server on the next port.

As strict as GitHub where it matters: a workflow must have been pushed before it can start, and the storage
server refuses a request that still carries the token. The first build of a repository fails, later ones succeed.
"""
import argparse, base64, io, json, os, pathlib, re, subprocess, tempfile, threading, time, zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

p = argparse.ArgumentParser(description=__doc__)
p.add_argument("--port", type=int, default=18082)
p.add_argument("--token", default="geheim")
a = p.parse_args()
root = pathlib.Path(tempfile.mkdtemp())
BASIC = "Basic " + base64.b64encode(f"x-access-token:{a.token}".encode()).decode()
LOG = "\ufeff2026-12-26T12:00:00.0000000Z ##[group]Run dotnet publish\n2026-12-26T12:00:01.0000000Z \x1b[31mMainWindow.xaml.cs(9,5): error CS1002: ; expected\x1b[0m\n2026-12-26T12:00:02.0000000Z ##[error]Process completed with exit code 1.\n"
runs, lock = [], threading.Lock()


def iso(t): return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))


def view(run):
    age = time.time() - run["start"]
    status = "queued" if age < 2 else "in_progress" if age < 9 else "completed"
    return {"id": run["id"], "run_number": run["number"], "status": status, "conclusion": run["end"] if status == "completed" else None,
            "created_at": iso(run["start"]), "html_url": "https://github.com/" + run["repo"], "head_commit": {"message": run["message"]}}


class Base(BaseHTTPRequestHandler):
    def log_message(self, *x): pass

    def answer(self, status, headers, data=b""):
        self.send_response(status)
        for k, v in headers.items(): self.send_header(k, v)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def json(self, status, body): self.answer(status, {"Content-Type": "application/json"}, json.dumps(body).encode())


class GitHub(Base):
    def serve(self):
        url = urlsplit(self.path)
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if url.path.startswith("/api/"):
            if self.headers.get("Authorization") != "Bearer " + a.token: return self.json(401, {"message": "Bad credentials"})
            with lock: return self.api(self.command, url.path[4:], json.loads(body or b"{}"))
        if self.headers.get("Authorization") != BASIC: return self.answer(401, {"WWW-Authenticate": 'Basic realm="git"'})
        env = {**os.environ, "GIT_PROJECT_ROOT": str(root), "GIT_HTTP_EXPORT_ALL": "1", "PATH_INFO": url.path, "QUERY_STRING": url.query, "REMOTE_USER": "test",
               "REQUEST_METHOD": self.command, "CONTENT_TYPE": self.headers.get("Content-Type", ""), "CONTENT_LENGTH": str(len(body))}
        if self.headers.get("Content-Encoding"): env["HTTP_CONTENT_ENCODING"] = self.headers["Content-Encoding"]
        head, _, data = subprocess.run(["git", "http-backend"], input=body, env=env, capture_output=True).stdout.partition(b"\r\n\r\n")
        headers = dict(l.split(": ", 1) for l in head.decode().split("\r\n") if ": " in l)
        self.answer(int(headers.pop("Status", "200").split()[0]), headers, data)
    do_GET = do_POST = serve

    def api(self, method, path, body):
        if path == "/user": return self.json(200, {"login": "testperson"})
        if m := re.fullmatch(r"/user/repos|/orgs/([\w.-]+)/repos", path):
            owner, name = m[1] or "testperson", body["name"]
            folder = root / owner / (name + ".git")
            if not re.fullmatch(r"[\w.-]+", name): return self.json(422, {"message": "Validation Failed"})
            if folder.exists(): return self.json(422, {"message": "Repository creation failed.", "errors": [{"message": "name already exists on this account"}]})
            subprocess.run(["git", "init", "-q", "--bare", "-b", "main", folder], check=True)
            subprocess.run(["git", "-C", folder, "config", "http.receivepack", "true"], check=True)
            return self.json(201, {"name": name, "owner": {"login": owner}, "private": body.get("private", False)})
        m = re.fullmatch(r"/repos/([\w.-]+/[\w.-]+)/actions/(.*)", path)
        if not m or not (root / (m[1] + ".git")).exists(): return self.json(404, {"message": "Not Found"})
        repo, rest = m[1], m[2]
        if w := re.fullmatch(r"workflows/([\w.-]+)/(runs|dispatches)", rest):
            known = subprocess.run(["git", "-C", root / (repo + ".git"), "show", "main:.github/workflows/" + w[1]], capture_output=True, text=True)
            if known.returncode: return self.json(404, {"message": "Not Found"})
            mine = [r for r in runs if r["repo"] == repo]
            if w[2] == "runs": return self.json(200, {"workflow_runs": [view(r) for r in reversed(mine)]})
            message = subprocess.run(["git", "-C", root / (repo + ".git"), "log", "-1", "--format=%B", body["ref"]], capture_output=True, text=True).stdout.strip()
            runs.append({"id": 100 + len(runs), "number": len(mine) + 1, "repo": repo, "start": time.time(), "message": message, "end": "success" if mine else "failure"})
            return self.answer(204, {})
        if r := re.fullmatch(r"runs/(\d+)/(jobs|artifacts|cancel)", rest):
            run = next(x for x in runs if x["id"] == int(r[1]))
            now = view(run)
            if r[2] == "cancel": run["start"], run["end"] = time.time() - 60, "cancelled"; return self.json(202, {})
            if r[2] == "artifacts": return self.json(200, {"artifacts": [{"id": run["id"], "name": "Rechner-exe", "size_in_bytes": 64_000_000, "expired": False}] if now["conclusion"] == "success" else []})
            done = now["status"] == "completed"
            steps = [("Set up job", "completed", "success"), ("Programm bauen", "completed" if done else "in_progress", now["conclusion"])]
            return self.json(200, {"jobs": [{"id": run["id"], "name": "Windows-Programm (EXE)", "status": now["status"], "conclusion": now["conclusion"],
                                             "steps": [{"name": n, "status": s, "conclusion": c} for n, s, c in steps] if now["status"] != "queued" else []}]})
        if r := re.fullmatch(r"(jobs/\d+/logs|artifacts/\d+/zip)", rest): return self.answer(302, {"Location": f"http://127.0.0.1:{a.port + 1}/{r[1]}"})
        self.json(404, {"message": "Not Found"})


class Storage(Base):
    def do_GET(self):
        if self.headers.get("Authorization"): return self.answer(400, {}, b"InvalidAuthenticationInfo")
        if self.path.endswith("logs"): return self.answer(200, {}, LOG.encode())
        out = io.BytesIO()
        with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z: z.writestr("Rechner.exe", b"MZ" + bytes(range(256)) * 4000)
        self.answer(200, {"Content-Type": "application/zip"}, out.getvalue())


threading.Thread(target=ThreadingHTTPServer(("127.0.0.1", a.port + 1), Storage).serve_forever, daemon=True).start()
ThreadingHTTPServer(("127.0.0.1", a.port), GitHub).serve_forever()

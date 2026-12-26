#!/usr/bin/env python3
"""Stand-in for the OpenAI Responses API: only the model is fake, the agent under test is the real Codex.

GET  /v1/models      two models
POST /v1/responses   first turn: asks Codex to run a shell command, then to write a file with apply_patch,
                     then answers with the command's real output in the text (proof of a full agent loop)
GET  /_log           what was received (headers without the token, tool names, tool outputs)
"""
import argparse, json, re, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOG, LOCK = [], threading.Lock()
TOKEN = "mock-access-token"
COMMAND = "echo codexdev-$((20+22)) && pwd && printf 'b\\na\\n' | sort | head -1"
PATCH = "*** Begin Patch\n*** Add File: hallo.txt\n+Hallo aus Codex\n*** End Patch\n"


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a): pass

    def reply(self, code, body, kind="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path.startswith("/_log"):
            with LOCK: return self.reply(200, LOG)
        if self.path.startswith("/v1/models"):
            return self.reply(200, {"models": [
                {"slug": "gpt-5.5", "display_name": "GPT-5.5", "visibility": "list"},
                {"slug": "gpt-6.1-sol", "display_name": "GPT-6.1 Sol", "visibility": "list"},
                {"slug": "gpt-hidden", "display_name": "Hidden", "visibility": "hide"}]})
        self.reply(404, {"error": {"message": "not found"}})

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if self.headers.get("Authorization") != f"Bearer {TOKEN}":
            return self.reply(401, {"error": {"message": "bad token", "code": "invalid_token"}})
        if not self.path.startswith("/v1/responses"):
            return self.reply(404, {"error": {"message": "not found"}})
        body = json.loads(raw)
        items = body.get("input", [])
        outputs = [i for i in items if i.get("type") in ("function_call_output", "custom_tool_call_output")]
        tools = []
        # Newer models get their tools as the first input item ("Responses Lite") instead of the "tools" field.
        specs = (body.get("tools") or []) + [t for i in items if i.get("type") == "additional_tools" for t in i.get("tools", [])]
        for t in specs:
            tools.append(t.get("name") or t.get("type"))
            tools += [f"{t.get('name')}.{x.get('name')}" for x in t.get("tools", []) if isinstance(x, dict)]
        with LOCK:
            LOG.append({"model": body.get("model"), "store": body.get("store"), "stream": body.get("stream"),
                        "tools": tools, "tool_specs": specs, "outputs": outputs,
                        "user_agent": self.headers.get("User-Agent"), "originator": self.headers.get("originator")})
        last_user = max([n for n, i in enumerate(items) if i.get("role") == "user"], default=-1)
        step = len([i for i in items[last_user + 1:] if i.get("type", "").endswith("call_output")])
        user = json.dumps(items[last_user]) if last_user >= 0 else ""
        rid = f"resp_{len(LOG)}"
        events = [{"type": "response.created", "response": {"id": rid}}]
        tools += [n.split(".", 1)[1] for n in tools if n.startswith("functions.")]
        shell = next((n for n in tools if n in ("exec_command", "shell_command", "shell", "local_shell")), None)
        if "nur text" in user.lower() or (step == 0 and not shell) or step >= 2:
            seen = json.dumps([o.get("output") for o in outputs], ensure_ascii=False)
            found = re.search(r"codexdev-\d+", seen)
            text = f"Fertig. Der Befehl hat **{found.group(0) if found else 'nichts'}** ausgegeben und `hallo.txt` liegt im Projekt."
            item = {"type": "message", "role": "assistant", "id": f"msg_{rid}", "content": [{"type": "output_text", "text": text}]}
            events.append({"type": "response.output_item.added", "output_index": 0, "item": {**item, "content": []}})
            for part in re.findall(r"\S+\s*", text):
                events.append({"type": "response.output_text.delta", "item_id": item["id"], "output_index": 0, "content_index": 0, "delta": part})
        elif step == 0:
            args = {"cmd": COMMAND} if shell == "exec_command" else {"command": COMMAND}
            item = {"type": "function_call", "id": f"fc_{rid}", "call_id": f"call_{rid}", "name": shell, "arguments": json.dumps(args)}
        else:
            item = {"type": "custom_tool_call", "id": f"ct_{rid}", "call_id": f"call_{rid}", "name": "apply_patch", "input": PATCH}
        events.append({"type": "response.output_item.done", "output_index": 0, "item": item})
        events.append({"type": "response.completed", "response": {"id": rid, "usage": {
            "input_tokens": 1200, "input_tokens_details": {"cached_tokens": 200}, "output_tokens": 40,
            "output_tokens_details": {"reasoning_tokens": 0}, "total_tokens": 1240}}})
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Connection", "close")
        self.end_headers()
        for e in events:
            self.wfile.write(f"event: {e['type']}\ndata: {json.dumps(e)}\n\n".encode())
            self.wfile.flush()
            if e["type"].endswith("delta"): time.sleep(0.03)
        self.close_connection = True


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--port", type=int, default=18080)
    port = p.parse_args().port
    ThreadingHTTPServer.daemon_threads = True
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()

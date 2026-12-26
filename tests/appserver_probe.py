#!/usr/bin/env python3
"""Drives a desktop `codex app-server` the way the app does, to check the protocol the app relies on."""
import json, os, subprocess, sys, threading, queue, tempfile, pathlib
binary, base = sys.argv[1], sys.argv[2]
policy = sys.argv[3] if len(sys.argv) > 3 else "untrusted"
home, work = tempfile.mkdtemp(), tempfile.mkdtemp()
cfg = ['model="gpt-6.1-sol"', 'model_provider="openai_chatgpt_plan"', 'model_providers.openai_chatgpt_plan.name="ChatGPT plan"',
       f'model_providers.openai_chatgpt_plan.base_url="{base}"', 'model_providers.openai_chatgpt_plan.env_key="ACCESS_TOKEN"',
       'model_providers.openai_chatgpt_plan.wire_api="responses"', 'model_providers.openai_chatgpt_plan.requires_openai_auth=false',
       'model_providers.openai_chatgpt_plan.supports_websockets=false']
cmd = [binary] + sum([["-c", c] for c in cfg], [])
p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
                     env={"PATH": os.environ["PATH"], "HOME": home, "CODEX_HOME": home, "ACCESS_TOKEN": "mock-access-token"})
q = queue.Queue()
threading.Thread(target=lambda: ([q.put(l) for l in p.stdout], q.put(None)), daemon=True).start()
n = 0
def send(o): p.stdin.write(json.dumps(o) + "\n"); p.stdin.flush()
def handle(m):
    print("<<", json.dumps(m)[:int(os.environ.get("W", "420"))])
    if "method" in m and "id" in m:
        send({"id": m["id"], "result": {"decision": "accept"}})
def call(method, params):
    global n; n += 1; mine = n
    print(">>", method, json.dumps(params)[:200]); send({"id": mine, "method": method, "params": params})
    while True:
        l = q.get(timeout=60)
        if l is None: sys.exit("server ended")
        m = json.loads(l); handle(m)
        if m.get("id") == mine and "method" not in m: return m.get("result")
def until(method):
    while True:
        m = json.loads(q.get(timeout=60)); handle(m)
        if m.get("method") == method: return m
call("initialize", {"clientInfo": {"name": "codexdev", "title": "CodexDEV", "version": "0.1.0"}, "capabilities": {"experimentalApi": True}}); send({"method": "initialized"})
t = call("thread/start", {"cwd": work, "approvalPolicy": policy, "sandbox": "danger-full-access"})
tid = t["thread"]["id"]
call("turn/start", {"threadId": tid, "input": [{"type": "text", "text": "Teste die Werkzeuge"}]})
until("turn/completed")
print("FILE:", (pathlib.Path(work) / "hallo.txt").read_text())
for m, a in (("thread/list", {"limit": 5}), ("thread/read", {"threadId": tid, "includeTurns": True})): call(m, a)
p.stdin.close(); p.wait(10)

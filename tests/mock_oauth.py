#!/usr/bin/env python3
"""Stand-in for auth.openai.com that is as strict as the documented flow. Needs only Python and openssl.

It checks every parameter, issues one client id, signs real RS256 identity tokens, rotates refresh tokens
and refuses a used one. GET /_state shows what happened. ?mode= on /_set changes behaviour:
bad_nonce, bad_signature, no_scope, expire (the next refresh fails with refresh_token_expired).
"""
import argparse, base64, hashlib, json, pathlib, re, secrets, subprocess, tempfile, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlencode, urlsplit

b64 = lambda b: base64.urlsafe_b64encode(b).rstrip(b"=").decode()
work = pathlib.Path(tempfile.mkdtemp())
key = work / "key.pem"
subprocess.run(["openssl", "genrsa", "-out", key, "2048"], check=True, capture_output=True)
modulus = bytes.fromhex(subprocess.run(["openssl", "rsa", "-in", key, "-noout", "-modulus"], check=True, capture_output=True, text=True).stdout.strip().split("=")[1])
CLIENT, codes = "app_" + secrets.token_hex(8), {}
state = {"errors": [], "authorize": [], "refreshes": 0, "revoked": 0, "refresh_token": None, "mode": "", "host": None}
SCOPE = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"


def sign(claims):
    text = b64(json.dumps({"alg": "RS256", "kid": "k1", "typ": "JWT"}).encode()) + "." + b64(json.dumps(claims).encode())
    raw = subprocess.run(["openssl", "dgst", "-sha256", "-sign", key], input=text.encode(), check=True, capture_output=True).stdout
    if state["mode"] == "bad_signature": raw = raw[:-1] + bytes([raw[-1] ^ 1])
    return text + "." + b64(raw)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def reply(self, code, body, location=None):
        data = json.dumps(body).encode()
        self.send_response(code)
        if location: self.send_header("Location", location)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def fail(self, code, why):
        state["errors"].append(f"{code}: {why}")
        self.reply(400, {"error": code, "error_description": why})

    def do_GET(self):
        url = urlsplit(self.path)
        q = {k: v[0] for k, v in parse_qs(url.query).items()}
        issuer = f"http://{self.headers['Host']}"
        if url.path == "/_state": return self.reply(200, state)
        if url.path == "/_set": state["mode"] = q.get("mode", ""); return self.reply(200, state)
        if url.path == "/.well-known/openid-configuration":
            return self.reply(200, {"issuer": issuer, "jwks_uri": issuer + "/jwks", "revocation_endpoint": issuer + "/revoke"})
        if url.path == "/jwks":
            return self.reply(200, {"keys": [{"kty": "RSA", "kid": "k1", "use": "sig", "alg": "RS256", "n": b64(modulus), "e": "AQAB"}]})
        if url.path != "/authorize": return self.reply(404, {})
        first = q.get("client_id") == "dynamic_agent_client"
        problems = [n for n, ok in {
            "client_id": first or q.get("client_id") == CLIENT, "agent_name_hint": ("agent_name_hint" in q) == first,
            "ext_agent_host_id": re.fullmatch(r"urn:uuid:[0-9a-f-]{36}", q.get("ext_agent_host_id", "")) and (args.any_host or state["host"] in (None, q["ext_agent_host_id"])),
            "response_type": q.get("response_type") == "code", "redirect_uri": re.fullmatch(r"http://127\.0\.0\.1:\d+/auth/callback", q.get("redirect_uri", "")),
            "scope": q.get("scope") == SCOPE, "resource": q.get("resource") == "https://api.openai.com/v1", "state": len(q.get("state", "")) >= 32,
            "nonce": len(q.get("nonce", "")) >= 32, "code_challenge_method": q.get("code_challenge_method") == "S256", "code_challenge": len(q.get("code_challenge", "")) == 43,
        }.items() if not ok]
        if problems: return self.fail("invalid_request", ", ".join(problems))
        state["host"] = q["ext_agent_host_id"]
        state["authorize"].append(q["client_id"])
        code = secrets.token_urlsafe(24)
        codes[code] = q
        self.reply(302, {}, q["redirect_uri"] + "?" + urlencode({"code": code, "state": q["state"], **({"client_id": CLIENT} if first else {})}))

    def do_POST(self):
        if not self.headers.get("Content-Type", "").startswith("application/x-www-form-urlencoded"): return self.fail("invalid_request", "content type")
        f = {k: v[0] for k, v in parse_qs(self.rfile.read(int(self.headers["Content-Length"])).decode()).items()}
        if f.get("client_id") != CLIENT: return self.fail("invalid_client", "client_id")
        if self.path == "/revoke":
            if f.get("token") != state["refresh_token"] or f.get("token_type_hint") != "refresh_token": return self.fail("invalid_request", "revoke")
            state["revoked"] += 1
            return self.reply(200, {})
        if f.get("resource") != "https://api.openai.com/v1": return self.fail("invalid_request", "resource")
        answer = {"access_token": "mock-access-token", "token_type": "Bearer", "expires_in": 3600, "scope": SCOPE}
        if state["mode"] == "no_scope": answer["scope"] = "openid"
        if f.get("grant_type") == "authorization_code":
            q = codes.pop(f.get("code"), None)
            if not q: return self.fail("invalid_grant", "code")
            if b64(hashlib.sha256(f.get("code_verifier", "").encode()).digest()) != q["code_challenge"]: return self.fail("invalid_grant", "verifier")
            if f.get("redirect_uri") != q["redirect_uri"]: return self.fail("invalid_grant", "redirect_uri")
            nonce = "x" if state["mode"] == "bad_nonce" else q["nonce"]
            answer["id_token"] = sign({"iss": f"http://{self.headers['Host']}", "aud": CLIENT, "sub": "user-1", "email": "test@example.com", "nonce": nonce, "iat": int(time.time()), "exp": int(time.time()) + 3600})
        elif f.get("grant_type") == "refresh_token":
            if "scope" in f: return self.fail("invalid_scope", "scope on refresh")
            if state["mode"] == "expire": return self.fail("refresh_token_expired", "expired")
            if f.get("refresh_token") != state["refresh_token"]: return self.fail("refresh_token_reused", "reused")
            state["refreshes"] += 1
        else: return self.fail("unsupported_grant_type", "grant")
        answer["refresh_token"] = state["refresh_token"] = "rt_" + secrets.token_hex(12)
        self.reply(200, answer)


p = argparse.ArgumentParser(description=__doc__)
p.add_argument("--port", type=int, default=18081)
p.add_argument("--any-host", action="store_true", help="for the interface tests, which start as a new installation several times")
args = p.parse_args()
ThreadingHTTPServer(("127.0.0.1", args.port), Handler).serve_forever()

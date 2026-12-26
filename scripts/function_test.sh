#!/bin/bash
# Runs the function test in a simulator: the real Codex in the app, a stand-in for the model on this Mac.
# Usage: scripts/function_test.sh path/to/CodexDEV.app      Result: build/selftest.json
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
app=$1 bundle=com.codexdev.studio port=${PORT:-18080}
device=${SIMULATOR:-$(xcrun simctl list devices available -j | python3 -c '
import json,sys
d=json.load(sys.stdin)["devices"]
found=[(r,x["udid"]) for r in sorted(d,reverse=True) if "iOS" in r for x in d[r] if x["name"].startswith("iPhone")]
print(found[0][1])')}
xcrun simctl bootstatus "$device" -b >/dev/null
python3 "$root/tests/mock_responses.py" --port "$port" & server=$!
python3 "$root/tests/mock_oauth.py" --port $((port + 1)) & oauth=$!
trap 'kill $server $oauth' EXIT
xcrun simctl install "$device" "$app"
data=$(xcrun simctl get_app_container "$device" $bundle data)
xcrun simctl launch --terminate-running-process --stderr="$root/build/selftest.stderr" "$device" $bundle -selftest "http://127.0.0.1:$port/v1" -oauth "http://127.0.0.1:$((port + 1))"
result=$data/Documents/selftest.json
for _ in $(seq 300); do
  sleep 1
  if [[ -f $result ]] && grep -q '"done" : true' "$result"; then break; fi
done
cp "$result" "$root/build/selftest.json" || true
cp "$data/Library/Logs/codex.log" "$root/build/codex.log" 2>/dev/null || true
curl -s "http://127.0.0.1:$port/_log" >"$root/build/mock-log.json" || true
find ~/Library/Logs/DiagnosticReports -name 'CodexDEV*' -newer "$root/build/selftest.stderr" -exec cp {} "$root/build/" \; 2>/dev/null || true
python3 - "$root/build/selftest.json" "$root/build/mock-log.json" <<'P'
import json, sys
r = json.load(open(sys.argv[1]))
for c in r["checks"]: print("ok    " if c["ok"] else "FAILED", c["name"], "--", c["detail"][:300].replace("\n", "\\n"))
print({k: v for k, v in r.items() if k not in ("checks", "log", "notifications")})
for x in json.load(open(sys.argv[2])): print("request:", x["model"], " ".join(x["tools"]), "| outputs:", json.dumps(x["outputs"])[:300])
if not r.get("ok"): print(r.get("log", "")); sys.exit("function test failed" + ("" if r.get("done") else " (did not finish)"))
P

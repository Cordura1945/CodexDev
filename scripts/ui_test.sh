#!/bin/bash
# Walks through the app in a simulator, with stand-ins for the model and the sign-in. Pictures: build/shots
set -euo pipefail
cd "$(dirname "$0")/.."
device=${SIMULATOR:-$(xcrun simctl list devices available -j | python3 -c '
import json,sys
d=json.load(sys.stdin)["devices"]
found=[(r,x["udid"]) for r in sorted(d,reverse=True) if "iOS" in r for x in d[r] if x["name"].startswith("iPhone")]
print(found[0][1])')}
mkdir -p build/shots
rm -f build/shots/*.png
python3 tests/mock_responses.py --port 18080 & server=$!
python3 tests/mock_oauth.py --port 18081 --any-host & oauth=$!
python3 tests/mock_github.py --port 18082 & github=$!
trap 'kill $server $oauth $github' EXIT
status=0
TEST_RUNNER_SHOTS=$PWD/build/shots xcodebuild test -project App/CodexDEV.xcodeproj -scheme CodexDEV -destination "id=$device" -derivedDataPath build/derived \
  -parallel-testing-enabled NO >build/uitest.log 2>&1 || status=$?
grep -E "error:|Test Case|Executed|\*\* TEST" build/uitest.log | cut -c1-3000 | head -60 || true
# Small copies in the log, for reading a run without downloading the pictures.
if [[ ${SHOTS_IN_LOG:-} ]]; then
  for f in build/shots/*.png; do
    [[ -e $f ]] || continue
    sips -Z 1000 -s format jpeg -s formatOptions 60 "$f" --out "${f%.png}.jpg" >/dev/null
    echo "SHOT $(basename "$f" .png) $(base64 -i "${f%.png}.jpg" | tr -d '\n')"
  done
fi
exit $status

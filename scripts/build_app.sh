#!/bin/bash
# Builds the app. The engine must be in build/engine/<platform> (engine/build.sh and engine/git/build.sh).
# Usage: scripts/build_app.sh simulator|device     device also packs the unsigned IPA: build/CodexDEV-<version>-unsigned.ipa
set -euo pipefail
cd "$(dirname "$0")/.."
platform=${1:?simulator or device}
bash scripts/fetch_frameworks.sh
python3 scripts/make_resources.py
command -v xcodegen >/dev/null || HOMEBREW_NO_AUTO_UPDATE=1 brew install xcodegen
(cd App && xcodegen generate --quiet)
case $platform in
simulator) sdk=iphonesimulator destination='generic/platform=iOS Simulator' configuration=Debug ;;
device) sdk=iphoneos destination='generic/platform=iOS' configuration=Release ;;
*) echo "simulator or device" >&2; exit 2 ;;
esac
log=build/xcodebuild-$platform.log
if ! xcodebuild -project App/CodexDEV.xcodeproj -scheme CodexDEV -sdk $sdk -destination "$destination" -configuration $configuration \
  -derivedDataPath build/derived -IDEBuildingContinueBuildingAfterErrors=YES build >"$log" 2>&1; then
  grep -A 6 -E 'error:|fatal|Undefined|ld: ' "$log" | awk '!seen[$0]++' | head -200
  tail -20 "$log"
  exit 1
fi
grep -E 'warning:' "$log" | grep '/App/Sources/' | sort -u | head -40 || true
[[ $platform == device ]] || exit 0

app=build/derived/Build/Products/Release-iphoneos/CodexDEV.app
# What an iPhone would refuse: another platform, a missing framework, a leftover signature.
for binary in "$app/CodexDEV" "$app"/Frameworks/*.framework; do
  [[ -d $binary ]] && binary=$binary/$(basename "$binary" .framework)
  xcrun vtool -show-build "$binary" | grep -q 'platform IOS$' || { echo "not built for iPhone: $binary" >&2; exit 1; }
  otool -L "$binary" | awk '/@rpath/{print $1}' | while read -r needed; do
    [[ -e $app/Frameworks/${needed#@rpath/} ]] || { echo "$binary needs $needed" >&2; exit 1; }
  done
done
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Info.plist")
stage=$(mktemp -d)
mkdir "$stage/Payload"
cp -R "$app" "$stage/Payload/"
ipa=$PWD/build/CodexDEV-$version-unsigned.ipa
rm -f "$ipa"
(cd "$stage" && zip -qry "$ipa" Payload)
(cd build && shasum -a 256 "$(basename "$ipa")" | tee "$(basename "$ipa").sha256")
du -sh "$ipa" "$app"

#!/bin/bash
# Builds CodexCore.framework (OpenAI's Codex app-server for iOS) and rg.framework from pinned sources.
# Usage: engine/build.sh device|simulator      Output: build/engine/<platform>/*.framework
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
root=$(dirname "$here")
platform=${1:?device or simulator}
work=${CODEXDEV_ENGINE_WORK:-$root/build/engine-work}
output=$root/build/engine/$platform
version=0.160.0
checksum=e9ba182239bb984f1d24a57c8b3abb3da127e0a108e5f17d7a9038688cf4369c
toolchain=1.96.1
export IPHONEOS_DEPLOYMENT_TARGET=17.0
case $platform in
device) target=aarch64-apple-ios sdk=iphoneos triple=arm64-apple-ios17.0 slice=ios-arm64 ;;
simulator) target=aarch64-apple-ios-sim sdk=iphonesimulator triple=arm64-apple-ios17.0-simulator slice=ios-arm64_x86_64-simulator ;;
*) echo "device or simulator" >&2; exit 2 ;;
esac

frameworks=$root/build/frameworks/ios_system.xcframework/$slice
clang=(xcrun --sdk "$sdk" clang -target "$triple" -isysroot "$(xcrun --sdk "$sdk" --show-sdk-path)" -fobjc-arc -fmodules -Os -Wall
  -I "$frameworks/ios_system.framework/Headers" -I "$here")
# Seconds, against half an hour of Rust.
"${clang[@]}" -fsyntax-only "$here/CodexHost.m" "$here/Commands.m"

mkdir -p "$work" "$output"
if [[ ! -f $work/codex.tar.gz ]]; then
  curl -fLsS --retry 3 "https://codeload.github.com/openai/codex/tar.gz/refs/tags/rust-v$version" -o "$work/codex.tar.gz.part"
  echo "$checksum  $work/codex.tar.gz.part" | shasum -a 256 -c -
  mv "$work/codex.tar.gz.part" "$work/codex.tar.gz"
fi
# A fresh tree each time; rsync keeps the times of unchanged files, so Cargo builds only what changed.
stage=$(mktemp -d "$work/stage.XXXXXX")
tar -xzf "$work/codex.tar.gz" --strip-components=1 -C "$stage"
(cd "$stage" && git init -q . && git apply --whitespace=nowarn "$here/codex-ios.patch" && rm -rf .git)
mkdir -p "$work/source"
rsync -a --no-times --checksum --delete "$stage/" "$work/source/"
rm -rf "$stage"

rustup toolchain install "$toolchain" --profile minimal --no-self-update >/dev/null
rustup target add --toolchain "$toolchain" "$target"
export CARGO_TARGET_DIR=$work/target
export CARGO_PROFILE_RELEASE_LTO=${CODEXDEV_LTO:-off} CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16
export CARGO_PROFILE_RELEASE_OPT_LEVEL=s CARGO_PROFILE_RELEASE_DEBUG=0 CARGO_PROFILE_RELEASE_STRIP=none
(cd "$work/source/codex-rs" && RUSTUP_TOOLCHAIN=$toolchain cargo build --locked --release --target "$target" -p codexdev-embedded)

framework=$output/CodexCore.framework
rm -rf "$framework" && mkdir -p "$framework/Headers" "$framework/Modules" "$framework/Licenses"
"${clang[@]}" -dynamiclib "$here/CodexHost.m" "$here/Commands.m" "$CARGO_TARGET_DIR/$target/release/libcodexdev_embedded.a" \
  -F "$frameworks" -framework ios_system -framework UIKit -framework Foundation -framework CoreFoundation \
  -framework Security -framework SystemConfiguration -framework JavaScriptCore \
  -lobjc -lc++ -lz -liconv -Wl,-dead_strip -Wl,-S -Wl,-install_name,@rpath/CodexCore.framework/CodexCore \
  -Wl,-exported_symbols_list,"$here/exports.txt" -o "$framework/CodexCore"
xcrun strip -x "$framework/CodexCore"
cp "$here/CodexCore.h" "$framework/Headers/"
printf 'framework module CodexCore {\n  umbrella header "CodexCore.h"\n  export *\n}\n' >"$framework/Modules/module.modulemap"
cp "$here"/licenses/* "$framework/Licenses/"
cat >"$framework/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>CodexCore</string>
<key>CFBundleIdentifier</key><string>com.codexdev.core</string>
<key>CFBundleName</key><string>CodexCore</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>17.0</string>
</dict></plist>
PLIST

RG_BUILD_CACHE=$work/rg bash "$here/rg/build.sh" framework "$frameworks" "$platform"
rm -rf "$output/rg.framework" && cp -R "$work/rg/$platform/rg.framework" "$output/"
du -sh "$output"/*.framework
xcrun vtool -show-build "$framework/CodexCore" | grep -E 'platform|minos'

#!/bin/bash
# Builds GitCore.framework. Usage: engine/git/build.sh device|simulator    Output: build/engine/<platform>/GitCore.framework
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
root=$(cd "$here/../.." && pwd -P)
platform=${1:?device or simulator}
export IPHONEOS_DEPLOYMENT_TARGET=17.0
case $platform in
device) target=aarch64-apple-ios sdk=iphoneos triple=arm64-apple-ios17.0 slice=ios-arm64 ;;
simulator) target=aarch64-apple-ios-sim sdk=iphonesimulator triple=arm64-apple-ios17.0-simulator slice=ios-arm64_x86_64-simulator ;;
*) echo "device or simulator" >&2; exit 2 ;;
esac
toolchain=1.96.1
rustup toolchain install "$toolchain" --profile minimal --no-self-update >/dev/null
rustup target add --toolchain "$toolchain" "$target"
export CARGO_TARGET_DIR=${CODEXDEV_ENGINE_WORK:-$root/build/engine-work}/git-target
(cd "$here" && RUSTUP_TOOLCHAIN=$toolchain cargo build --locked --release --lib --target "$target")
framework=$root/build/engine/$platform/GitCore.framework
mkdir -p "$framework/Headers" "$framework/Modules" "$framework/Licenses"
frameworks=$root/build/frameworks/ios_system.xcframework/$slice
xcrun --sdk "$sdk" clang -target "$triple" -isysroot "$(xcrun --sdk "$sdk" --show-sdk-path)" -fobjc-arc -Os -Wall \
  -I "$frameworks/ios_system.framework/Headers" -dynamiclib "$here/GitHost.m" \
  -Wl,-force_load,"$CARGO_TARGET_DIR/$target/release/libcodexdev_git.a" \
  -F "$frameworks" -framework ios_system -framework Foundation -framework CoreFoundation -lz -liconv \
  -Wl,-dead_strip -Wl,-install_name,@rpath/GitCore.framework/GitCore \
  -Wl,-exported_symbol,_codexdev_git_prepare -Wl,-exported_symbol,_codexdev_git_call -Wl,-exported_symbol,_codexdev_git_free \
  -Wl,-exported_symbol,_codexdev_git_set_credentials -Wl,-exported_symbol,_codexdev_git_main -o "$framework/GitCore"
xcrun strip -x "$framework/GitCore"
cp "$here/GitCore.h" "$framework/Headers/"
printf 'framework module GitCore {\n  umbrella header "GitCore.h"\n  export *\n}\n' >"$framework/Modules/module.modulemap"
cp "$here"/licenses/* "$framework/Licenses/"
cat >"$framework/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>GitCore</string>
<key>CFBundleIdentifier</key><string>com.codexdev.git</string>
<key>CFBundleName</key><string>GitCore</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>17.0</string>
</dict></plist>
PLIST
du -sh "$framework"

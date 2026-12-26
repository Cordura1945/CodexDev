#!/bin/bash
# Xcode build phase: copies Codex and its command frameworks into the app, one slice each.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
case $PLATFORM_NAME in
iphoneos) engine=device slice=ios-arm64 ;;
iphonesimulator) engine=simulator slice=ios-arm64_x86_64-simulator ;;
*) exit 1 ;;
esac
target=${TARGET_BUILD_DIR:?}/${FRAMEWORKS_FOLDER_PATH:?}
mkdir -p "$target"
# Headers are for compiling only; the licence texts stay in.
rsync -a --delete --exclude Headers --exclude Modules \
  "$root"/build/engine/$engine/*.framework "$root"/build/frameworks/*.xcframework/$slice/*.framework "$target/"
for framework in "$target"/*.framework; do
  binary=$framework/$(basename "$framework" .framework)
  if lipo -archs "$binary" | grep -q ' '; then lipo -thin arm64 "$binary" -output "$binary"; fi
  # Simulators run only signed code; the IPA is signed as a whole when it is installed.
  if [[ $engine == simulator ]]; then codesign --force --sign - "$framework"; fi
done

#!/bin/bash
# Fetches the prebuilt command frameworks (checksums pinned by a-Shell's own Package.swift).
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
dest=$root/build/frameworks
mkdir -p "$dest"
fetch() {
  local name=$1 url=$2 sum=$3 work
  [[ -f $dest/.$name.$sum ]] && return
  work=$(mktemp -d)
  curl -fLsS --retry 3 "$url" -o "$work/a.zip"
  echo "$sum  $work/a.zip" | shasum -a 256 -c - >/dev/null || { echo "$name: wrong checksum" >&2; exit 1; }
  unzip -qo "$work/a.zip" -d "$work/x"
  rm -rf "$dest/$name.xcframework" "$dest"/."$name".*
  mv "$work/x/$name.xcframework" "$dest/"
  rm -rf "$work"
  touch "$dest/.$name.$sum"
  echo "$name"
}
shell=https://github.com/demrom/a-shell/releases/download/full-workers-bff0687c7fe8
tools=https://github.com/demrom/ios_system/releases/download/ios-system-preview-2c560334ecca
fetch ios_system $shell/ios_system-c9599f0.xcframework.zip c733481f6fed43d2159b82f7ea10bb217afda803ec434d6a5f0b97104e2cb5f3
fetch dash $shell/dash.xcframework.zip 219c1e8a38956c33337cef2d098a8d5c3d3190b65f8f276138e540354ea43d9d
fetch dashA $shell/dashA.xcframework.zip 1fce2f0e7da9ec4402c804b5d93197e8fcb50efe25d8e60e0e35afb6101aa24a
fetch dashB $shell/dashB.xcframework.zip 25533d4f7752a420509b3cb4ab01c66e453a25c3dbfc0c07b92d754ae47b3774
fetch dashC $shell/dashC.xcframework.zip 353d346ec2ee737db72649f8ed4d224d2a8aa73f52ddea61fdc75798d7423c1d
fetch dashD $shell/dashD.xcframework.zip 7fc0065bb0c6e830ac40ff021c4b09034376abe02a30caa839d49e6717649ada
fetch dashE $shell/dashE.xcframework.zip a557b33fd88faf0cc1d831619872242b13022b5defe95e50171ff2e8bb34c083
fetch awk $tools/awk.xcframework.zip d797f840ca1f749273a4dc966b99c1b822c3dc9b513e43d75f7e062dd1fd5d7d
fetch files $tools/files.xcframework.zip 88a9f39c248e3ab05d1110d2e0a9f602dc5da16a6fc9191574dcaa7d121efaa2
fetch shell $tools/shell.xcframework.zip dedafb755fa062afd96b37d15a98953f7696ee3509f57426b6914d3a66da2e52
fetch tar $tools/tar.xcframework.zip 58b9fe593c232a308e2c72c452457138b3d2c5109b17d42da3e1c81b84be4c29
fetch text $tools/text.xcframework.zip e6851aae912cfd0dd5cdf99f24b06c35df26bd82f3ed81566add6e6802381e4d

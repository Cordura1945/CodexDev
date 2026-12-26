#!/bin/bash
# Fills a build template like the app does (App/Sources/Workspace/Templates.swift).
# Usage: scripts/fill_template.sh ios|android|windows <new folder> "<name>" <identifier>
set -euo pipefail
cd "$(dirname "$0")/.."
kind=$1 out=$2 name=$3 id=$4
lower=$(tr A-Z a-z <<<"$id")
mkdir -p "$out/.github/workflows"
cp -R "App/Resources/Templates/$kind/." "$out/"
mv "$out/build.yml" "$out/.github/workflows/build.yml"
mv "$out/gitignore" "$out/.gitignore"
[[ ! -e $out/__ID__.csproj ]] || mv "$out/__ID__.csproj" "$out/$id.csproj"
find "$out" -type f -exec perl -pi -e "s/__NAME__/$name/g; s/__ID__/$id/g; s/__LOWER__/$lower/g" {} +

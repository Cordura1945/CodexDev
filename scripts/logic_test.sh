#!/bin/bash
# Checks the app's Foundation-only code, on a Mac or on Linux.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
"${SWIFTC:-swiftc}" -o "$out/logic" App/Sources/Engine/JSON.swift App/Sources/Chat/ChatEntry.swift App/Sources/Chat/Instructions.swift App/Sources/Workspace/GitHub.swift App/Sources/Workspace/Templates.swift tests/logic/*.swift
"$out/logic"

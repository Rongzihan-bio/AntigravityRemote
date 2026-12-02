#!/bin/bash
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
mkdir -p "$ROOT/build/ModuleCache"
xcrun swiftc -module-cache-path "$ROOT/build/ModuleCache" \
    "$ROOT/AntigravityRemote/DeepLinkRouter.swift" "$ROOT/Tests/RouteTests.swift" \
    -o "$ROOT/build/route-tests"
"$ROOT/build/route-tests"

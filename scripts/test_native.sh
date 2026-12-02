#!/bin/bash
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$ROOT"
xcodegen generate
mkdir -p build
if [[ -z "${SIMULATOR_ID:-}" ]]; then
    SIMULATOR_ID="$(xcrun simctl list devices available -j | python3 -c '
import json,sys
devices=[d for k,ds in json.load(sys.stdin)["devices"].items() if "iOS" in k for d in ds if d["isAvailable"] and "iPhone" in d["name"]]
small=[d for d in devices if "SE" in d["name"]]
if not devices: raise SystemExit("Install an iOS Simulator runtime in Xcode first")
print((small or devices)[0]["udid"])
')"
fi
xcodebuild -project AntigravityRemote.xcodeproj -scheme AntigravityRemote \
    -configuration Debug -destination "platform=iOS Simulator,id=$SIMULATOR_ID" \
    -derivedDataPath build -clonedSourcePackagesDirPath build/SourcePackages \
    -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 90 \
    -maximum-test-execution-time-allowance 180 \
    CODE_SIGN_IDENTITY=- AGREMOTE_API_KEY="" test 2>&1 | tee build/native-tests.log

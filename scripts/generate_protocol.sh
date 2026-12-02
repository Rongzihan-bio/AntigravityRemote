#!/bin/bash
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
: "${PROTOC:=protoc}"
: "${PROTOC_GEN_SWIFT:=protoc-gen-swift}"
VERSION="$("$PROTOC_GEN_SWIFT" --version)"
[[ "$VERSION" == *"1.41.0"* ]] || { echo "Expected protoc-gen-swift 1.41.0, got $VERSION" >&2; exit 1; }
"$PROTOC" --version
"$PROTOC" --plugin="protoc-gen-swift=$PROTOC_GEN_SWIFT" \
    --swift_out="$ROOT/AntigravityRemote/Native/Generated" \
    -I "$ROOT/Protocol" "$ROOT/Protocol/remote_validation.proto"
echo "Generated checked-in Swift protocol projections with $VERSION"

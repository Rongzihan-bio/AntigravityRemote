#!/bin/bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
cd "$ROOT"
command -v xcodebuild >/dev/null || { echo "Error: install Xcode first." >&2; exit 1; }
command -v python3 >/dev/null || { echo "Error: Python 3 (included with Xcode) is required." >&2; exit 1; }
xcrun --sdk iphoneos --show-sdk-path >/dev/null

if [[ -f project.yml ]]; then
    if ! command -v xcodegen >/dev/null; then
        command -v brew >/dev/null || { echo "Error: install XcodeGen (brew install xcodegen)." >&2; exit 1; }
        HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install xcodegen
    fi
    xcodegen generate
fi
if [[ ! -f AntigravityRemote/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png ]]; then
    mkdir -p build/ModuleCache
    CLANG_MODULE_CACHE_PATH="$ROOT/build/ModuleCache" swift scripts/generate_icon.swift "$ROOT"
fi

mkdir -p build dist
SERVICE_CONFIG_MODE="${AGREMOTE_SERVICE_CONFIG:-official}"
SERVICE_CONFIG_FILE="$ROOT/build/service-config.json"
python3 scripts/prepare_service_config.py prepare --mode "$SERVICE_CONFIG_MODE" --output "$SERVICE_CONFIG_FILE"
echo "Building unsigned iOS device Release…"
xcodebuild \
    -project AntigravityRemote.xcodeproj \
    -scheme AntigravityRemote \
    -configuration Release \
    -sdk iphoneos \
    -destination 'generic/platform=iOS' \
    -derivedDataPath build \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    AGREMOTE_API_KEY="" \
    build 2>&1 | tee build/build.log

APP="$ROOT/build/Build/Products/Release-iphoneos/AntigravityRemote.app"
[[ -d "$APP" ]] || { echo "Error: built app is missing." >&2; exit 1; }
# Keep service configuration out of xcodebuild settings, compiler output and logs.
# Install only after compilation, before optional ldid and packaging.
python3 scripts/prepare_service_config.py install --config "$SERVICE_CONFIG_FILE" --plist "$APP/Info.plist"
python3 - "$APP/Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    info = plistlib.load(f)
assert info["CFBundleIdentifier"] == "com.local.antigravity.remote"
assert info["MinimumOSVersion"] == "16.0", info.get("MinimumOSVersion")
assert any(t.get("CFBundleURLName") == "com.local.antigravity.remote"
           and "agremote" in t.get("CFBundleURLSchemes", [])
           for t in info.get("CFBundleURLTypes", [])), "agremote scheme missing"
print("Verified bundle ID, iOS 16.0 minimum, and agremote URL scheme.")
PY

STAGING="$(mktemp -d "$ROOT/dist/.package.XXXXXX")"
trap 'rm -rf -- "$STAGING"' EXIT
mkdir -p "$STAGING/Payload"
ditto --norsrc --noextattr "$APP" "$STAGING/Payload/AntigravityRemote.app"
PACKAGED_APP="$STAGING/Payload/AntigravityRemote.app"
if command -v ldid >/dev/null; then
    # Sign embedded runtime libraries too, if a future Xcode version adds them.
    while IFS= read -r -d '' library; do ldid -S "$library"; done < <(find "$PACKAGED_APP" -type f -name '*.dylib' -print0)
    ldid -S"$ROOT/AntigravityRemote/AntigravityRemote.entitlements" "$PACKAGED_APP/AntigravityRemote"
    ldid -e "$PACKAGED_APP/AntigravityRemote" > "$STAGING/entitlements.plist"
    python3 - "$STAGING/entitlements.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'rb') as f:
    entitlements = plistlib.load(f)
assert entitlements['application-identifier'] == 'com.local.antigravity.remote'
assert entitlements['keychain-access-groups'] == ['com.local.antigravity.remote']
print('Verified app-scoped Keychain entitlements.')
PY
    echo "Applied ldid ad-hoc signature (no certificate/provisioning profile)."
else
    echo "ldid not found; the installer must sign with AntigravityRemote/AntigravityRemote.entitlements for Keychain persistence."
fi
(
    cd "$STAGING"
    COPYFILE_DISABLE=1 /usr/bin/zip -qry "$STAGING/AntigravityRemote-unsigned.ipa" Payload
)
/usr/bin/unzip -tq "$STAGING/AntigravityRemote-unsigned.ipa"
mv -f "$STAGING/AntigravityRemote-unsigned.ipa" "$ROOT/dist/AntigravityRemote-unsigned.ipa"
python3 scripts/prepare_service_config.py verify --config "$SERVICE_CONFIG_FILE" \
    --ipa "$ROOT/dist/AntigravityRemote-unsigned.ipa" --metadata "$ROOT/dist/build-info.json" \
    --commit "$(git rev-parse HEAD 2>/dev/null || echo unknown)"
cp "$ROOT/dist/AntigravityRemote-unsigned.ipa" "$ROOT/dist/AntigravityRemote-unsigned.tipa"
(
    cd "$ROOT/dist"
    shasum -a 256 AntigravityRemote-unsigned.ipa AntigravityRemote-unsigned.tipa > SHA256SUMS
)
echo ""
echo "IPA: $ROOT/dist/AntigravityRemote-unsigned.ipa"
echo "TIPA: $ROOT/dist/AntigravityRemote-unsigned.tipa"
echo "Unsigned: no Apple certificate or provisioning profile; ldid, if present, is ad-hoc only."
echo "Size: $(stat -f '%z' "$ROOT/dist/AntigravityRemote-unsigned.ipa") bytes ($(du -h "$ROOT/dist/AntigravityRemote-unsigned.ipa" | awk '{print $1}'))"
echo "URL scheme validation (built Info.plist):"
plutil -extract CFBundleURLTypes json -o - "$APP/Info.plist"
echo ""

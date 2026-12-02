#!/usr/bin/env python3
"""Resolve build-only service configuration; never print its value or download JS to disk."""
import argparse
import hashlib
import http.client
import json
import os
from pathlib import Path
import plistlib
import re
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile


class ConfigurationError(Exception):
    pass


class NoRedirects(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise ConfigurationError("Official resource redirected; review the pinned source before retrying.")


def source_entry(manifest):
    entries = [entry for entry in manifest["sources"] if entry["artifact"] == "hub.js"]
    if len(entries) != 1:
        raise ConfigurationError("Expected exactly one pinned hub.js source.")
    entry = entries[0]
    url = urllib.parse.urlsplit(entry["url"])
    if (url.scheme != "https" or url.hostname != "www.gstatic.com"
            or url.username or url.password or url.port not in (None, 443)
            or url.fragment or not url.path.startswith("/_/mss/boq-jetski/")):
        raise ConfigurationError("Official configuration must come from the pinned HTTPS gstatic resource.")
    if not re.fullmatch(r"[0-9a-f]{64}", entry["sha256"]):
        raise ConfigurationError("Invalid source checksum.")
    if not isinstance(entry["bytes"], int) or not 0 < entry["bytes"] <= 12 * 1024 * 1024:
        raise ConfigurationError("Invalid source size.")
    return entry


def extract_key(payload, entry):
    if len(payload) != entry["bytes"] or hashlib.sha256(payload).hexdigest() != entry["sha256"]:
        raise ConfigurationError("Official resource size/checksum changed; refusing to guess configuration.")
    matches = re.findall(rb'\bConfigService\.API_KEY\s*=\s*[\"\']([^\"\']+)[\"\']', payload)
    if len(matches) != 1 or not re.fullmatch(rb"AIza[0-9A-Za-z_-]{35}", matches[0]):
        raise ConfigurationError("Expected one valid ConfigService.API_KEY assignment in the verified source.")
    return matches[0].decode("ascii")


def official_configuration(manifest, opener=None):
    entry = source_entry(manifest)
    # Explicitly avoid ambient proxy credentials, browser cookies, auth handlers and redirects.
    opener = opener or urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirects())
    request = urllib.request.Request(entry["url"], headers={"User-Agent": "AntigravityRemote-build", "Accept-Encoding": "identity"})
    for attempt in range(3):
        try:
            with opener.open(request, timeout=30) as response:
                if response.status != 200:
                    raise ConfigurationError("Official resource returned a non-success status.")
                payload = response.read(entry["bytes"] + 1)
            break
        except (OSError, urllib.error.URLError, http.client.HTTPException) as error:
            retryable = not isinstance(error, urllib.error.HTTPError) or error.code in (408, 429, 500, 502, 503, 504)
            if attempt == 2 or not retryable:
                raise ConfigurationError("Cannot fetch the pinned official resource. Check connectivity or use explicit local/none mode.") from error
            time.sleep(2 ** attempt)
    return {"api_key": extract_key(payload, entry), "source": {
        "kind": "official-public-web", "host": "www.gstatic.com",
        "artifact": "hub.js", "sha256": entry["sha256"], "bytes": entry["bytes"]}}


def local_configuration(path):
    assignments = re.findall(r"^\s*AGREMOTE_API_KEY\s*=\s*([^\r\n]*)", path.read_text(), re.M)
    if len(assignments) != 1 or not re.fullmatch(r"[A-Za-z0-9_-]{1,256}", assignments[0].strip()):
        raise ConfigurationError("Local configuration must contain one nonempty AGREMOTE_API_KEY value.")
    return {"api_key": assignments[0].strip(), "source": {"kind": "local-private"}}


def write_private_json(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary = tempfile.mkstemp(prefix=".service-config-", dir=path.parent)
    try:
        with os.fdopen(descriptor, "w") as output:
            json.dump(data, output)
            output.write("\n")
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def install_configuration(config, path):
    info = plistlib.loads(path.read_bytes())
    info["AGRemoteAPIKey"] = config["api_key"]
    path.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))


def verify_package(config, path, require_official=False):
    if require_official and config["source"]["kind"] != "official-public-web":
        raise ConfigurationError("Public package must use verified official public configuration, never local credentials.")
    with zipfile.ZipFile(path) as package:
        if package.testzip() is not None:
            raise ConfigurationError("Package integrity check failed.")
        info = plistlib.loads(package.read("Payload/AntigravityRemote.app/Info.plist"))
    if info.get("AGRemoteAPIKey", "") != config["api_key"]:
        raise ConfigurationError("Packaged configuration does not match the prepared source.")
    if (info.get("CFBundleIdentifier") != "com.local.antigravity.remote"
            or info.get("MinimumOSVersion") != "16.0"
            or not any("agremote" in item.get("CFBundleURLSchemes", []) for item in info.get("CFBundleURLTypes", []))):
        raise ConfigurationError("Package identity, minimum iOS version or URL scheme is invalid.")
    return {"version": info.get("CFBundleShortVersionString"), "build": info.get("CFBundleVersion"),
            "bundle_id": info["CFBundleIdentifier"], "minimum_ios": info["MinimumOSVersion"],
            "signing": "unsigned-no-apple-certificate", "service_configuration": config["source"]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    prepare = sub.add_parser("prepare")
    prepare.add_argument("--mode", choices=["official", "local", "none"], default="official")
    prepare.add_argument("--manifest", type=Path, default=Path("Protocol/source-manifest.json"))
    prepare.add_argument("--local", type=Path, default=Path("Config/Secrets.xcconfig"))
    prepare.add_argument("--output", type=Path, required=True)
    install = sub.add_parser("install")
    install.add_argument("--config", type=Path, required=True)
    install.add_argument("--plist", type=Path, required=True)
    verify = sub.add_parser("verify")
    verify.add_argument("--config", type=Path, required=True)
    verify.add_argument("--ipa", type=Path, required=True)
    verify.add_argument("--metadata", type=Path)
    verify.add_argument("--commit", default="unknown")
    verify.add_argument("--require-official", action="store_true")
    args = parser.parse_args()
    try:
        if args.command == "prepare":
            # Never leave stale prepared configuration after a failed refresh.
            args.output.unlink(missing_ok=True)
            if args.mode == "official":
                config = official_configuration(json.loads(args.manifest.read_text()))
            elif args.mode == "local":
                config = local_configuration(args.local)
            else:
                config = {"api_key": "", "source": {"kind": "none"}}
            write_private_json(args.output, config)
            print("Prepared service configuration: " + config["source"]["kind"] + " (value withheld).")
        else:
            config = json.loads(args.config.read_text())
            if args.command == "install":
                install_configuration(config, args.plist)
                print("Installed service configuration into the unsigned app (value withheld).")
            else:
                metadata = verify_package(config, args.ipa, args.require_official)
                metadata["commit"] = args.commit
                if args.metadata:
                    args.metadata.write_text(json.dumps(metadata, indent=2) + "\n")
                print("Verified package identity and service configuration provenance (value withheld).")
    except (ConfigurationError, OSError, ValueError, KeyError, zipfile.BadZipFile) as error:
        # No traceback, response body, downloaded script or configured value in logs.
        message = str(error) if isinstance(error, ConfigurationError) else "Invalid or unavailable build configuration/package."
        parser.exit(1, "Error: " + message + "\n")


if __name__ == "__main__":
    main()

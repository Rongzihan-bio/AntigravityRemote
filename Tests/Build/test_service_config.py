import contextlib
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import plistlib
import stat
import tempfile
import unittest
from unittest.mock import patch
import zipfile

SCRIPT = Path(__file__).resolve().parents[2] / "scripts/prepare_service_config.py"
spec = importlib.util.spec_from_file_location("service_config", SCRIPT)
service = importlib.util.module_from_spec(spec)
spec.loader.exec_module(service)


class ServiceConfigurationTests(unittest.TestCase):
    def setUp(self):
        # Deliberately synthetic, assembled at runtime; no real configuration in fixtures.
        self.key = "AIza" + "x" * 35
        self.payload = ('_.Wg.ConfigService.API_KEY="' + self.key + '";').encode()
        self.entry = {"artifact": "hub.js", "url": "https://www.gstatic.com/_/mss/boq-jetski/fixture",
                      "bytes": len(self.payload), "sha256": hashlib.sha256(self.payload).hexdigest()}
        self.manifest = {"sources": [self.entry]}
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def test_extracts_only_expected_assignment_after_checksum_validation(self):
        self.assertEqual(service.extract_key(self.payload, self.entry), self.key)

    def test_rejects_same_size_tampering_and_truncation(self):
        for payload in [self.payload.replace(b"Wg", b"Xg"), self.payload[:-1]]:
            with self.assertRaises(service.ConfigurationError):
                service.extract_key(payload, self.entry)

    def test_rejects_ambiguous_or_unrecognized_assignments(self):
        for payload in [self.payload + self.payload, self.payload.replace(b"API_KEY", b"OTHER_KEY"), b'ConfigService.API_KEY="invalid";']:
            entry = dict(self.entry, bytes=len(payload), sha256=hashlib.sha256(payload).hexdigest())
            with self.assertRaises(service.ConfigurationError):
                service.extract_key(payload, entry)

    def test_rejects_untrusted_host_http_credentials_port_and_fragment(self):
        for url in ["http://www.gstatic.com/_/mss/boq-jetski/a", "https://www.gstatic.com.example.org/_/mss/boq-jetski/a",
                    "https://name@www.gstatic.com/_/mss/boq-jetski/a", "https://www.gstatic.com:444/_/mss/boq-jetski/a",
                    self.entry["url"] + "#fragment"]:
            with self.assertRaises(service.ConfigurationError):
                service.source_entry({"sources": [dict(self.entry, url=url)]})

    def test_rejects_oversized_or_duplicate_sources(self):
        for manifest in [{"sources": [dict(self.entry, bytes=20 * 1024 * 1024)]},
                         {"sources": [self.entry, self.entry]}, {"sources": []}]:
            with self.assertRaises(service.ConfigurationError):
                service.source_entry(manifest)

    def test_download_is_bounded_and_unauthenticated(self):
        response = io.BytesIO(self.payload)
        response.status = 200
        class Opener:
            def open(inner, request, timeout):
                headers = {k.lower(): v for k, v in request.header_items()}
                self.assertNotIn("cookie", headers)
                self.assertNotIn("authorization", headers)
                self.assertNotIn("x-goog-api-key", headers)
                self.assertEqual(timeout, 30)
                return response
        config = service.official_configuration(self.manifest, Opener())
        self.assertEqual(config["api_key"], self.key)
        self.assertEqual(config["source"]["kind"], "official-public-web")
        self.assertNotIn(self.key, json.dumps(config["source"]))

    def test_redirects_fail_closed(self):
        with self.assertRaises(service.ConfigurationError):
            service.NoRedirects().redirect_request(None, None, 302, "", {}, "https://example.com")

    def test_download_failure_does_not_expose_response_details(self):
        class Opener:
            def open(inner, *args, **kwargs):
                raise OSError(self.key)
        with patch.object(service.time, "sleep"), self.assertRaises(service.ConfigurationError) as result:
            service.official_configuration(self.manifest, Opener())
        self.assertNotIn(self.key, str(result.exception))

    def test_transient_network_failure_retries_same_public_resource(self):
        response = io.BytesIO(self.payload)
        response.status = 200
        from unittest.mock import Mock
        opener = Mock()
        opener.open.side_effect = [OSError("transient"), response]
        with patch.object(service.time, "sleep") as sleep:
            config = service.official_configuration(self.manifest, opener)
        self.assertEqual(config["api_key"], self.key)
        self.assertEqual(opener.open.call_count, 2)
        sleep.assert_called_once_with(1)

    def test_http_permission_failure_is_not_retried(self):
        from unittest.mock import Mock
        opener = Mock()
        opener.open.side_effect = service.urllib.error.HTTPError(self.entry["url"], 403, "denied", {}, None)
        with patch.object(service.time, "sleep") as sleep, self.assertRaises(service.ConfigurationError):
            service.official_configuration(self.manifest, opener)
        self.assertEqual(opener.open.call_count, 1)
        sleep.assert_not_called()

    def test_private_file_permissions_and_local_override(self):
        local = self.root / "Secrets.xcconfig"
        local.write_text("AGREMOTE_API_KEY = local-unit-test-value\n")
        config = service.local_configuration(local)
        path = self.root / "prepared.json"
        service.write_private_json(path, config)
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        self.assertEqual(json.loads(path.read_text())["api_key"], "local-unit-test-value")

    def test_rejects_empty_duplicate_and_injected_local_values(self):
        local = self.root / "Secrets.xcconfig"
        for text in ["AGREMOTE_API_KEY =\n", "AGREMOTE_API_KEY = one\nAGREMOTE_API_KEY = two\n",
                     "AGREMOTE_API_KEY = $(ANOTHER_SETTING)\n", "AGREMOTE_API_KEY = value with spaces\n"]:
            local.write_text(text)
            with self.assertRaises(service.ConfigurationError):
                service.local_configuration(local)

    def package(self, config):
        info = {"CFBundleIdentifier": "com.local.antigravity.remote", "MinimumOSVersion": "16.0",
                "CFBundleShortVersionString": "0.4.8", "CFBundleVersion": "14",
                "CFBundleURLTypes": [{"CFBundleURLSchemes": ["agremote"]}]}
        plist = self.root / "Info.plist"
        plist.write_bytes(plistlib.dumps(info))
        service.install_configuration(config, plist)
        package = self.root / "unsigned.ipa"
        with zipfile.ZipFile(package, "w") as archive:
            archive.write(plist, "Payload/AntigravityRemote.app/Info.plist")
        return package

    def test_injected_package_is_verified_but_metadata_has_no_key(self):
        config = {"api_key": self.key, "source": {"kind": "official-public-web"}}
        metadata = service.verify_package(config, self.package(config), require_official=True)
        self.assertNotIn(self.key, json.dumps(metadata))
        self.assertEqual(metadata["signing"], "unsigned-no-apple-certificate")

    def test_public_upload_rejects_local_configuration(self):
        config = {"api_key": "local-unit-test-value", "source": {"kind": "local-private"}}
        with self.assertRaises(service.ConfigurationError):
            service.verify_package(config, self.package(config), require_official=True)

    def test_verify_rejects_mismatched_package_key(self):
        config = {"api_key": self.key, "source": {"kind": "official-public-web"}}
        package = self.package(config)
        with self.assertRaises(service.ConfigurationError):
            service.verify_package(dict(config, api_key="mismatch"), package)

    def test_none_mode_builds_empty_configuration_without_network(self):
        path = self.root / "none.json"
        with patch("sys.argv", [str(SCRIPT), "prepare", "--mode", "none", "--output", str(path)]), \
                patch.object(service, "official_configuration", side_effect=AssertionError("unexpected network")), \
                contextlib.redirect_stdout(io.StringIO()):
            service.main()
        config = json.loads(path.read_text())
        self.assertEqual(config["api_key"], "")
        service.verify_package(config, self.package(config))

    def test_failed_refresh_removes_stale_configuration_and_redacts_error(self):
        path = self.root / "stale.json"
        path.write_text("old configuration")
        manifest = self.root / "manifest.json"
        manifest.write_text(json.dumps(self.manifest))
        output = io.StringIO()
        with patch("sys.argv", [str(SCRIPT), "prepare", "--manifest", str(manifest), "--output", str(path)]), \
                patch.object(service, "official_configuration", side_effect=OSError(self.key)), \
                contextlib.redirect_stderr(output), self.assertRaises(SystemExit):
            service.main()
        self.assertFalse(path.exists())
        self.assertNotIn(self.key, output.getvalue())


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3
"""Offline structural checks for security-critical release wiring."""

from pathlib import Path
import json
import plistlib
import unittest


ROOT = Path(__file__).resolve().parents[1]


class ReleaseStructureTests(unittest.TestCase):
    def test_public_config_has_no_token(self):
        for relative in ("RyougiWatch/Info.plist", "RyougiWatch2-0-Watch-App-Info.plist"):
            with (ROOT / relative).open("rb") as stream:
                values = plistlib.load(stream)
            self.assertNotIn("BridgeToken", values)
        config = (ROOT / "RyougiWatch/Config.xcconfig").read_text()
        self.assertNotIn("BRIDGE_TOKEN", config)
        self.assertIn("example.invalid", config)

    def test_client_uses_keychain_and_no_implicit_fallback(self):
        configuration = (ROOT / "RyougiWatch/Configuration.swift").read_text()
        self.assertIn("import Security", configuration)
        self.assertIn("SecItemAdd", configuration)
        self.assertIn("SecItemCopyMatching", configuration)
        self.assertIn("example.invalid", configuration)
        self.assertIn('appendingPathComponent("chat")', configuration)
        self.assertNotIn("BridgeToken\") as? String", configuration)

    def test_request_uses_bearer_without_logging_it(self):
        client = (ROOT / "RyougiWatch/OpenClawClient.swift").read_text()
        self.assertIn('request.setValue("Bearer \\(token)"', client)
        self.assertNotIn("print(", client)
        self.assertNotIn("debugPrint(", client)
        self.assertNotIn("NSLog(", client)

    def test_signing_is_generic(self):
        project = (ROOT / "RyougiWatch.xcodeproj/project.pbxproj").read_text()
        self.assertNotIn("DEVELOPMENT_TEAM =", project)
        self.assertNotIn("CODE_SIGN_" + "IDENTITY =", project)
        self.assertEqual(project.count("PRODUCT_BUNDLE_IDENTIFIER = org.example."), 6)

    def test_theme_system_defaults_to_watch_ai(self):
        default_theme = (ROOT / "RyougiWatch/Theme/DefaultTheme.swift").read_text()
        example_theme = (ROOT / "RyougiWatch/Theme/RyougiTheme.swift").read_text()
        manager = (ROOT / "RyougiWatch/Theme/ThemeManager.swift").read_text()
        self.assertIn('appName: "Watch AI"', default_theme)
        self.assertIn('assistantName: "AI Assistant"', default_theme)
        self.assertIn("ThemePreset.defaultTheme", default_theme)
        self.assertIn("optional example theme", example_theme.lower())
        self.assertIn("selectedPreset = .defaultTheme", manager)

    def test_public_json_config_contains_theme_only(self):
        config = json.loads((ROOT / "Config.example.json").read_text())
        self.assertEqual(config["appName"], "Watch AI")
        self.assertEqual(config["assistantName"], "AI Assistant")
        forbidden = {"token", "apiKey", "secret", "password", "bridgeURL", "serverURL", "frp"}
        self.assertTrue(forbidden.isdisjoint(config))

    def test_theme_files_are_in_both_watch_source_phases(self):
        project = (ROOT / "RyougiWatch.xcodeproj/project.pbxproj").read_text()
        for name in ("ThemeConfig.swift", "ThemeManager.swift", "DefaultTheme.swift", "RyougiTheme.swift"):
            self.assertEqual(project.count(name + " in Sources"), 4, name)
        self.assertEqual(project.count('INFOPLIST_KEY_CFBundleDisplayName = "Watch AI";'), 4)

    def test_mit_license_is_present(self):
        license_text = (ROOT / "LICENSE").read_text()
        self.assertTrue(license_text.startswith("MIT License"))
        self.assertIn("RyougiWatch contributors", license_text)

    def test_private_artifact_classes_are_absent(self):
        forbidden_names = {".env", ".v21-git", "xcuserdata"}
        for path in ROOT.rglob("*"):
            self.assertFalse(any(part in forbidden_names for part in path.relative_to(ROOT).parts))
            self.assertNotIn(path.suffix.lower(), {".ipa", ".p12", ".mobileprovision", ".xcarchive"})

    def test_required_release_files_exist(self):
        for relative in (
            "README.md",
            "ASSET-NOTICE.md",
            "Config.example.json",
            "FINAL_RELEASE_REPORT.md",
            "FINAL_SECRET_SCAN_REPORT.md",
            "LICENSE",
            "OPEN_SOURCE_CHECKLIST.md",
            "PUBLIC_BUILD_TEST_REPORT.md",
            "RyougiWatch.xcodeproj/project.pbxproj",
            "RyougiWatch/Config.local.xcconfig.example",
            "RyougiWatch/Theme/ThemeConfig.swift",
            "RyougiWatch/Theme/ThemeManager.swift",
            "RyougiWatch/Theme/DefaultTheme.swift",
            "RyougiWatch/Theme/RyougiTheme.swift",
            "Server/config.example.env",
            "scripts/audit_release.py",
        ):
            self.assertTrue((ROOT / relative).is_file(), relative)


if __name__ == "__main__":
    unittest.main(verbosity=2)

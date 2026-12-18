#!/usr/bin/env python3
"""Validate public-release version and build-setting invariants."""

from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]


class ReleaseStructureTests(unittest.TestCase):
    def read(self, relative: str) -> str:
        return (ROOT / relative).read_text(encoding="utf-8")

    def test_required_public_files_exist(self) -> None:
        for relative in (
            "README.md",
            "README.zh-CN.md",
            "SECURITY.md",
            "LICENSE",
            "CHANGELOG.md",
            "RELEASE_NOTES_v2.5.2.md",
            "RELEASE_NOTES_v2.5.1.md",
            "RELEASE_NOTES_v2.5.0.md",
        ):
            self.assertTrue((ROOT / relative).is_file(), relative)

    def test_public_configs_have_empty_tokens(self) -> None:
        for relative in (
            "RyougiWatch/Config.xcconfig",
            "RyougiWatch/Config.example.xcconfig",
        ):
            contents = self.read(relative)
            private_settings = [
                line.strip()
                for line in contents.splitlines()
                if line.strip().startswith(("BRIDGE_PRODUCTION_BASE_URL", "BRIDGE_TOKEN"))
            ]
            self.assertEqual(private_settings, ["BRIDGE_PRODUCTION_BASE_URL =", "BRIDGE_TOKEN ="], relative)

    def test_bridge_template_leaves_credentials_and_upstream_empty(self) -> None:
        contents = self.read("Server/config.example.env")
        settings = dict(line.split("=", 1) for line in contents.splitlines() if line and not line.startswith("#"))
        for key in (
            "BRIDGE_TOKEN", "BRIDGE_PROVIDER_ADMIN_TOKEN", "BRIDGE_AGENT_UPLOAD_TOKEN",
            "OPENCLAW_HTTP_URL", "OPENCLAW_HTTP_TOKEN", "OPENCLAW_GATEWAY_TOKEN",
            "OPENCLAW_AGENT", "OPENCLAW_ACTION_AGENT", "OPENCLAW_SDK_ROOT",
            "DIRECT_URL", "DIRECT_API_KEY", "DEEPSEEK_API_KEY", "BRAVE_SEARCH_API_KEY",
        ):
            self.assertEqual(settings[key], "", key)
        self.assertEqual(settings["MOCK_MODE"], "true")

    def test_project_has_no_hardcoded_token_or_personal_signing_id(self) -> None:
        project = self.read("RyougiWatch.xcodeproj/project.pbxproj")
        self.assertNotRegex(project, r"BRIDGE_TOKEN\s*=\s*[\"'][^\"']+[\"']")
        self.assertNotRegex(project, r"DEVELOPMENT_TEAM\s*=\s*[A-Z0-9]{10}")
        identifiers = re.findall(r'PRODUCT_BUNDLE_IDENTIFIER\s*=\s*"?([^;"\s]+)', project)
        self.assertTrue(identifiers)
        self.assertTrue(all(value.startswith("org.example.ryougiwatch") for value in identifiers))

    def test_release_version_is_v252(self) -> None:
        project = self.read("RyougiWatch.xcodeproj/project.pbxproj")
        self.assertIn("MARKETING_VERSION = 2.5.2;", project)
        self.assertIn("CURRENT_PROJECT_VERSION = 4;", project)
        self.assertNotIn("MARKETING_VERSION = 2.3.1;", project)

    def test_private_local_files_are_ignored(self) -> None:
        ignored = self.read(".gitignore")
        self.assertIn("**/.env", ignored)
        self.assertIn("RyougiWatch/Config.local.xcconfig", ignored)


if __name__ == "__main__":
    unittest.main(verbosity=2)

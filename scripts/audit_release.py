#!/usr/bin/env python3
"""Audit a RyougiWatch source tree without printing matched secrets."""

from __future__ import annotations

import argparse
from pathlib import Path
import re
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
PRIVATE_NAMES = {
    "Server/.env",
    "RyougiWatch/Config.local.xcconfig",
}
PRIVATE_SUFFIXES = {
    ".p8",
    ".p12",
    ".pfx",
    ".mobileprovision",
    ".sqlite",
    ".sqlite3",
    ".db",
    ".ipa",
    ".xcarchive",
    ".log",
}
SKIPPED_DIRECTORIES = {
    ".git",
    ".release",
    ".v21-git",
    ".v23-git",
    "DerivedData",
    "build",
    "work",
    "__pycache__",
}
TEXT_PATTERNS = (
    ("private key", re.compile(r"-----BEGIN (?:RSA |EC |DSA |OPENSSH )?PRIVATE KEY-----")),
    (
        "GitHub token",
        re.compile(r"\b(?:gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,})\b"),
    ),
    ("OpenAI-style key", re.compile(r"\bsk-(?:proj-|live-)?[A-Za-z0-9_-]{20,}\b")),
    ("AWS access key", re.compile(r"\bAKIA[0-9A-Z]{16}\b")),
    (
        "literal bearer credential",
        re.compile(
            r"Authorization[,:\s]+Bearer\s+[A-Za-z0-9._~+/=-]{20,}",
            re.IGNORECASE,
        ),
    ),
    (
        "private IPv4 address",
        re.compile(
            r"(?<![\d.])(?:10\.(?:\d{1,3}\.){2}\d{1,3}|"
            r"192\.168\.(?:\d{1,3}\.)\d{1,3}|"
            r"172\.(?:1[6-9]|2\d|3[01])\.(?:\d{1,3}\.)\d{1,3})(?![\d.])"
        ),
    ),
    ("personal macOS path", re.compile(r"(?<![\w.-])/Users/[^/\s\"']+")),
    (
        "personal Bundle identifier",
        re.compile(r"\bcom\.(?:kennyzhou|yourname)(?:[.\w-]*)", re.IGNORECASE),
    ),
    (
        "non-empty Apple Team ID",
        re.compile(r"\bDEVELOPMENT_TEAM\s*=\s*[A-Z0-9]{10}\b"),
    ),
    (
        "hardcoded Bridge token",
        re.compile(r"\bBRIDGE_TOKEN\s*=\s*[\"'][^\"'\s]{16,}[\"']"),
    ),
    (
        "deployment-specific endpoint",
        re.compile(r"(?:\bapi\.ha1f110f8\b|\brem@192\.168\.|nyat\.app)", re.IGNORECASE),
    ),
)
TOKEN_ASSIGNMENT = re.compile(
    r"^\s*(?:BRIDGE_TOKEN|OPENCLAW_HTTP_TOKEN|OPENCLAW_GATEWAY_TOKEN)\s*=\s*(.*?)\s*$"
)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--known-values-file",
        type=Path,
        help="Optional newline-separated private values stored outside this repository.",
    )
    return parser.parse_args()


def repository_files() -> list[Path]:
    try:
        result = subprocess.run(
            ["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"],
            cwd=ROOT,
            check=True,
            capture_output=True,
        )
    except (FileNotFoundError, subprocess.CalledProcessError):
        result = None

    if result is not None:
        names = [
            name
            for name in result.stdout.decode("utf-8", "surrogateescape").split("\0")
            if name
        ]
        return [ROOT / name for name in names if (ROOT / name).is_file()]

    files = []
    for path in ROOT.rglob("*"):
        relative = path.relative_to(ROOT)
        if any(part in SKIPPED_DIRECTORIES for part in relative.parts):
            continue
        if path.is_file():
            files.append(path)
    return files


def text_for(path: Path) -> str | None:
    try:
        data = path.read_bytes()
    except OSError:
        return None
    if b"\0" in data:
        return None
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        return None


def token_assignment_is_literal(line: str) -> bool:
    match = TOKEN_ASSIGNMENT.match(line)
    if not match:
        return False
    value = match.group(1).strip().strip("\"'")
    if len(value) < 32:
        return False
    lowered = value.lower()
    return not any(
        marker in lowered
        for marker in (
            "replace-with",
            "paste-your",
            "your-private",
            "your-token",
            "<",
            "$(",
            "${",
        )
    )


def main() -> int:
    args = parse_args()
    known_path = args.known_values_file
    if known_path is not None and ROOT in known_path.resolve().parents:
        print("ERROR known-values-file must be stored outside the repository", file=sys.stderr)
        return 2

    known_values: list[str] = []
    if known_path is not None:
        try:
            known_values = [
                line.strip()
                for line in known_path.read_text(encoding="utf-8").splitlines()
                if line.strip() and not line.lstrip().startswith("#")
            ]
        except OSError as error:
            print(f"ERROR cannot read known-values-file: {error}", file=sys.stderr)
            return 2

    findings: list[tuple[str, Path, int | None]] = []
    files = repository_files()
    for path in files:
        relative = path.relative_to(ROOT)
        relative_text = relative.as_posix()
        if relative_text in PRIVATE_NAMES:
            findings.append(("private local configuration file", path, None))
            continue
        if path.suffix.lower() in PRIVATE_SUFFIXES:
            findings.append(("private or generated binary file", path, None))
            continue

        contents = text_for(path)
        if contents is None:
            continue
        is_auditor = relative_text == "scripts/audit_release.py"
        for line_number, line in enumerate(contents.splitlines(), 1):
            if not is_auditor:
                for category, pattern in TEXT_PATTERNS:
                    if pattern.search(line):
                        findings.append((category, path, line_number))
                        break
            if token_assignment_is_literal(line):
                findings.append(("literal token assignment", path, line_number))
            if any(value in line for value in known_values):
                findings.append(("known private value", path, line_number))

    if findings:
        for category, path, line_number in findings:
            location = path.relative_to(ROOT).as_posix()
            if line_number is not None:
                location += f":{line_number}"
            print(f"FAIL {category}: {location}")
        print(f"Release audit failed with {len(findings)} finding(s).")
        return 1

    print(
        f"Release audit: PASS ({len(files)} files, "
        f"{len(known_values)} private comparison values)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

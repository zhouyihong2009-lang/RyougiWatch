#!/usr/bin/env python3
"""Fail-closed release scan that never prints matched values."""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path


TEXT_SUFFIXES = {
    "", ".c", ".cc", ".cfg", ".conf", ".css", ".env", ".example",
    ".h", ".html", ".ini", ".json", ".md", ".plist", ".py", ".sh",
    ".swift", ".toml", ".txt", ".xml", ".xcconfig", ".pbxproj", ".ps1",
    ".service", ".yaml", ".yml",
}
PROHIBITED_SUFFIXES = {
    ".ipa", ".xcarchive", ".dSYM", ".mobileprovision", ".p12", ".pfx",
    ".cer", ".crt", ".key", ".pem", ".sqlite", ".sqlite3", ".db", ".log",
    ".zip", ".7z", ".rar", ".tar", ".gz", ".pub",
}
PROHIBITED_PARTS = {
    "xcuserdata", "DerivedData", "__pycache__", ".venv", ".build", ".ssh",
}

PATTERNS = {
    "private-key": re.compile(r"-----BEGIN (?:[A-Z ]+ )?PRIVATE KEY-----"),
    "authorization-value": re.compile(r"(?i)authorization\s*[:=]\s*[\"']?bearer\s+[A-Za-z0-9._~+/=-]{12,}"),
    "credential-assignment": re.compile(
        r"(?i)(?<![A-Za-z0-9_])(?:api[_-]?key|token|secret|password|cookie|webhook[_-]?secret)"
        r"\s*[:=]\s*[\"']?([^\"'\s,;}]{12,})"
    ),
    "provider-token": re.compile(
        r"\b(?:sk-[A-Za-z0-9_-]{20,}|gh[pousr]_[A-Za-z0-9]{20,}|"
        r"AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{20,}|"
        r"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,})\b"
    ),
    "ssh-endpoint": re.compile(
        r"(?i)\b(?:ssh:" + r"//|git" + r"@)[^\s\"'<>]+"
    ),
    "ssh-key-material": re.compile(
        r"(?m)^(?:ssh-rsa|ssh-ed25519|ecdsa-sha2-nistp(?:256|384|521))\s+[A-Za-z0-9+/=]{40,}"
    ),
    "frp-endpoint-assignment": re.compile(
        r"(?im)^\s*(?:server_addr|server_port|custom_domains|subdomain|remote_port)\s*=\s*([^\s#;]+)"
    ),
    "service-location-assignment": re.compile(
        r"(?m)^\s*(?:BRIDGE_HOST|GATEWAY_HOST|PUBLIC_HOST|FRP_SERVER_ADDR)\s*=\s*([^\s#;]+)"
    ),
    "username-assignment": re.compile(
        r"(?im)^\s*(?:User|UserName|Username|ServiceUser)\s*[:=]\s*([^\s#;]+)"
    ),
    "private-bundle-identifier": re.compile(
        r"(?i)PRODUCT_BUNDLE_IDENTIFIER\s*=\s*(?!org\.example(?:\.|;))[^;\s]+"
    ),
    "code-signing-identity": re.compile(r"(?i)CODE_SIGN_IDENTITY\s*=\s*[^;\s]+"),
    "private-absolute-path": re.compile(
        r"(?:/" + r"Users/|/" + r"home/|[A-Za-z]:\\" + r"Users\\)[^\s\"']+"
    ),
    "email": re.compile(r"(?i)(?<![\w.+-])[\w.+-]+@[\w.-]+\.[a-z]{2,}"),
    "ipv4": re.compile(r"(?<![\d.])(?:\d{1,3}\.){3}\d{1,3}(?::\d{1,5})?"),
    "network-url": re.compile(r"(?i)\b(?:https?|wss?)://[^\s\"'<>]+"),
    "apple-team-id": re.compile(r"(?i)DEVELOPMENT_TEAM\s*=\s*[A-Z0-9]{10}\b"),
    "device-udid": re.compile(r"(?i)\b[0-9a-f]{8}-[0-9a-f]{16}\b|\b[0-9a-f]{40}\b"),
}


def is_placeholder(value: str) -> bool:
    lowered = value.lower()
    return any(marker in lowered for marker in (
        "example.invalid", "example.com", "replace-with", "paste-your",
        "your-bridge", "your-gateway", "<bridge_token>", "${",
    ))


def allowed_match(category: str, value: str) -> bool:
    if is_placeholder(value):
        return True
    lowered = value.lower().rstrip(".,);]")
    if category == "ipv4":
        return lowered.startswith("127.0.0.1") or lowered.startswith("0.0.0.0")
    if category == "network-url":
        return any(host in lowered for host in (
            "127.0.0.1", "localhost", "apple.com/dtds/", "git-lfs.github.com/",
        ))
    if category == "email":
        return lowered.endswith("@example.com") or lowered.endswith("@example.invalid")
    if category in {"credential-assignment", "authorization-value"}:
        candidate = re.split(r"[:=]", value, maxsplit=1)[-1].strip(" \"'")
        if candidate.startswith(("AppConfiguration.", "KeychainTokenStore.", "os.getenv(", "String(")):
            return True
        return is_placeholder(candidate) or len(set(candidate)) <= 2
    if category in {"frp-endpoint-assignment", "service-location-assignment"}:
        candidate = value.split("=", 1)[-1].strip()
        return is_placeholder(candidate) or candidate in {"127.0.0.1", "0.0.0.0", "localhost"}
    if category == "username-assignment":
        return is_placeholder(value)
    return False


def decoded_text(path: Path) -> str | None:
    data = path.read_bytes()
    if b"\x00" not in data[:4096]:
        return data.decode("utf-8", errors="replace")
    # Scan readable metadata embedded in binaries without dumping it.
    chunks = re.findall(rb"[\x20-\x7e]{8,}", data)
    return "\n".join(chunk.decode("ascii", errors="ignore") for chunk in chunks)


def load_known_values(path: Path | None) -> list[str]:
    if path is None:
        return []
    values = []
    for line in path.read_text(encoding="utf-8").splitlines():
        value = line.strip()
        if len(value) >= 4 and not value.startswith("#"):
            values.append(value)
    return values


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("root", nargs="?", default=".")
    parser.add_argument("--known-values-file", type=Path)
    parser.add_argument("--include-git", action="store_true")
    args = parser.parse_args()

    root = Path(args.root).resolve()
    known_values = load_known_values(args.known_values_file)
    findings: set[tuple[str, str, int]] = set()
    scanned = 0
    binary_scanned = 0

    for path in sorted(root.rglob("*")):
        if not path.is_file() and not path.is_symlink():
            continue
        rel = path.relative_to(root)
        if not args.include_git and ".git" in rel.parts:
            continue
        if path.is_symlink():
            findings.add(("symlink-review", str(rel), 0))
            continue
        if any(part in PROHIBITED_PARTS for part in rel.parts):
            findings.add(("generated-or-private-artifact", str(rel), 0))
        if path.suffix in PROHIBITED_SUFFIXES:
            findings.add(("prohibited-binary-or-archive", str(rel), 0))

        scanned += 1
        text = decoded_text(path)
        if path.suffix.lower() not in TEXT_SUFFIXES:
            binary_scanned += 1
        if text is None:
            continue

        for number, line in enumerate(text.splitlines(), 1):
            for category, pattern in PATTERNS.items():
                for match in pattern.finditer(line):
                    value = match.group(0)
                    if not allowed_match(category, value):
                        findings.add((category, str(rel), number))
            for known in known_values:
                if known in line:
                    findings.add(("known-private-value", str(rel), number))

    for category, rel, line in sorted(findings):
        location = f"{rel}:{line}" if line else rel
        print(f"{category}\t{location}")
    print(f"SUMMARY\tfiles={scanned}\tbinary_metadata={binary_scanned}\tfindings={len(findings)}")
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())

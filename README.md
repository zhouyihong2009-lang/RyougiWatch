**English** | [简体中文](README.zh-CN.md)

# RyougiWatch / Watch AI

RyougiWatch is a customizable Apple Watch AI assistant client. A fresh installation uses the neutral product name **Watch AI** and assistant name **AI Assistant**. The original Ryougi-inspired appearance remains available only as an optional example theme.

## Features

- Native watchOS client built with SwiftUI
- Custom themes, names, colors, and SF Symbol avatars
- Bridge URL configured without editing source code
- Secure Bridge token storage in Apple Keychain
- Authenticated Bridge architecture
- Support for OpenClaw CLI or a compatible HTTP AI backend through the included Bridge
- Local conversation history, retry handling, and sanitized diagnostics

## Architecture

```text
Apple Watch App
       ↓ HTTPS + Bearer token
Bridge API
       ↓ private/local connection
AI Backend or Gateway
```

The Watch connects only to the Bridge URL selected by the user. A Gateway does not need to be exposed directly to the public internet. The Bridge may run in safe mock mode, call a locally installed OpenClaw CLI, or forward to a compatible HTTP backend.

This repository includes the watchOS client and Python Bridge. It does not include an AI model, OpenClaw, hosted infrastructure, DNS, TLS termination, or a tunnel service.

## Requirements

The Xcode project contains three existing targets:

- `RyougiWatch`: watchOS app with a recorded watchOS 9.0 deployment target.
- `RyougiWatch2.0 Watch App`: newer watchOS app with a recorded watchOS 26.2 deployment target.
- `RyougiWatch2.0`: container target for the newer Watch app.

Project metadata records Xcode tools versions 26.0/26.3 and Swift 5 language mode. Use a macOS/Xcode installation that provides the SDK required by the target you build. The Python Bridge requires Python 3.9 or newer and has no third-party Python dependencies.

## Installation

1. Clone the repository.
2. Open `RyougiWatch.xcodeproj` in Xcode.
3. Select each target and configure your own Apple Development Team.
4. Replace the generic `org.example.*` bundle identifiers with identifiers owned by you.
5. Build and launch the appropriate Watch target.
6. Swipe to the History page, open **Bridge 设置**, and enter only:
   - your Bridge base URL;
   - your Bridge token.

The URL is stored in local preferences. The token is stored in Keychain. If either value is missing, requests fail locally with a configuration error; the app has no hidden fallback service.

### Optional developer URL defaults

Copy:

```sh
cp RyougiWatch/Config.local.xcconfig.example RyougiWatch/Config.local.xcconfig
```

Edit only URL defaults in the local file. It is ignored by Git. Never place a token in an xcconfig or plist because build settings can become visible in products and logs.

## Bridge setup

```sh
cd Server
cp config.example.env .env
python3 -c 'import secrets; print(secrets.token_urlsafe(32))'
```

Put the generated value in `BRIDGE_TOKEN`. Leave `MOCK_MODE=true` for isolated testing, then run:

```sh
./start.sh
```

Use `OPENCLAW_MODE=cli` for a local OpenClaw installation or `OPENCLAW_MODE=http` for a compatible private HTTP backend. See [Server/README.md](Server/README.md) for the protocol and deployment settings.

## Customization

Open **History → 外观与名称** in the Watch app. Users can change:

- App Name shown inside the UI
- Assistant Name
- Theme preset
- Accent and background colors
- User and assistant chat-bubble colors
- Avatar using an Apple SF Symbol name

The default preset is defined in `RyougiWatch/Theme/DefaultTheme.swift`. `Config.example.json` documents the neutral configuration schema and contains no service credentials.

### RyougiTheme example

`RyougiWatch/Theme/RyougiTheme.swift` preserves the original dark crimson visual treatment and the “两仪式” assistant label as an **optional example theme**. It is not selected for new users. It contains no character image or third-party copyrighted artwork.

## Bridge API

The Watch sends `POST /chat` with JSON fields `message`, `session_id`, and `request_id`, plus:

```http
Authorization: Bearer <BRIDGE_TOKEN>
Content-Type: application/json
```

Successful responses use:

```json
{"success": true, "reply": "Example response"}
```

`GET /health` reports Bridge process status without credentials or upstream details.

## Security

The public repository contains no:

- API keys or real tokens
- Private Bridge, Gateway, FRP, or server addresses
- Personal user data, chat exports, hostnames, or local paths
- Apple Team IDs, device UDIDs, certificates, or provisioning profiles
- Private Git history or remote configuration

Bridge logs omit authorization headers, tokens, messages, session IDs, client addresses, upstream URLs, and raw subprocess errors. The committed network examples use loopback or the reserved `.invalid` top-level domain.

Run the repeatable release scan before publishing:

```sh
python3 scripts/audit_release.py .
python3 -m unittest -v scripts/test_release_structure.py
```

For private exact-value comparison, supply an untracked values file stored outside the repository with `--known-values-file`. Scanner output contains categories and locations, never matched text.

## Testing

Bridge tests use an ephemeral loopback server and mock all CLI/HTTP upstream calls:

```sh
cd Server
python3 -m unittest -v test_server.py
```

See [PUBLIC_BUILD_TEST_REPORT.md](PUBLIC_BUILD_TEST_REPORT.md) for the current Apple build-validation status and [FINAL_SECRET_SCAN_REPORT.md](FINAL_SECRET_SCAN_REPORT.md) for the final sanitized findings.

## Assets and copyright

The included application icon is newly generated neutral placeholder artwork. No original character image, animation screenshot, private screenshot, custom font, or third-party binary framework is included. Apple SF Symbols are referenced by system names and are not redistributed as files. See [ASSET-NOTICE.md](ASSET-NOTICE.md).

## License

This project is released under the [MIT License](LICENSE).

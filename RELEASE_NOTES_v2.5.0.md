# RyougiWatch v2.5.0

RyougiWatch v2.5.0 adds streamed AI replies designed for small watch screens.

## Highlights

- Streamed Bridge jobs using Server-Sent Events.
- One-character-at-a-time rendering with Swift grapheme-cluster handling.
- Three display modes and three typewriter speeds.
- A dedicated Settings page in the History swipe.
- Model thinking strength selection for `off`, `high`, and `max`.
- Streaming-aware job recovery and final-text reconciliation.

## Public source cleanup

This release is built from a separate public snapshot. It removes live endpoints, Bridge and Gateway tokens, Apple Team and personal Bundle identifiers, certificates, build products, Xcode user data, private diagnostics, personal filesystem paths, and deployment-specific reports.

The included configuration files use loopback or reserved `.invalid` examples and contain no working credential.

## Upgrade note

Copy `RyougiWatch/Config.example.xcconfig` to the ignored `RyougiWatch/Config.local.xcconfig`, then enter your own Bridge URL and private token. Copy `Server/config.example.env` to `.env` and use the same Bridge token there.

## Verification

- Bridge unit tests pass.
- watchOS simulator tests and an unsigned device-target build pass with the documented Xcode toolchain.
- Public source and release archive are scanned before publication.

The v2.5.0 source snapshot has not been installed on every supported physical Watch model. Validate signing, notification permission, local persistence, and real-device stream recovery in your own deployment.

## Compatibility

- `RyougiWatch` target: watchOS 9.0 or newer where supported by the current Xcode SDK.
- `RyougiWatch2.0 Watch App` target: watchOS 26.2 or newer.
- Bridge: Python 3.9 or newer.
- Streamed OpenClaw mode: Node.js and a compatible OpenClaw Gateway runtime.

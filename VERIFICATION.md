# Verification record

## v2.5.2

- The watchOS 26.2 simulator passed 38 XCTest cases, including a regression test for the tangent double-angle formula with a stacked fraction and nested superscript. Unsigned Release builds for generic watchOS hardware succeeded for both Watch schemes.
- A 40 mm Apple Watch SE simulator displayed the entire double-angle equation, including the fraction rule and squared term.
- The Bridge passed 54 tests with local synthetic upstreams. The file-delivery plugin passed its Node.js test. The public config and project passed six release-structure checks.
- The release audit checked private-value matches, credentials, private endpoints and paths, and signing identifiers. The source archive was generated from the audited commit.
- Device installation and each deployment’s live upstream configuration require validation in the target environment.

## v2.5.1 · 2026-12-06

- Xcode 26.3 built the unsigned Release for generic watchOS hardware.
- watchOS 26.2 Simulator, Apple Watch Series 11 (42 mm), ran 32 XCTest cases. Coverage includes theme and preferences, streamed snapshots and typewriter rendering, photo history serialization, Bridge URL validation, diagnostics, notifications, and text attachment parsing, storage, forwarding payload, and UTF-8 sharing representation.
- Simulator UI checks showed rich text, the small-screen composer, saving a received attachment, and the system share sheet displaying the synthetic filename.
- The Bridge passed 45 local tests. Synthetic HTTP/SSE upstreams and a fake Gateway SDK covered HTTP and Gateway chat, TokenFlux-compatible and DeepSeek routing, canonical model IDs, image eligibility and JPEG forwarding, text attachments, authentication, and job persistence.
- Physical-device installation, live upstreams, and real Windows or systemd deployment remain unverified.

## v2.5.0

Verification date: 2026-11-29

## Public-source audit

Executed:

```sh
python3 scripts/audit_release.py
python3 scripts/audit_release.py --known-values-file <external-private-values-file>
python3 -m unittest -v scripts/test_release_structure.py
```

Results:

- General release audit passed for all 66 tracked files.
- Exact-value audit passed against 12 values derived from the private development tree, including tokens, addresses, Bundle identifiers, Team ID, and local user paths.
- Release-structure tests passed 5/5.
- The private-values file was stored outside the repository and removed after the scan.

## Bridge tests

Executed:

```sh
cd Server
python3 -m unittest -v test_server.py
```

Result: 22/22 tests passed. This includes authentication, async jobs, persistence, recovery, Server-Sent Events, final-text publication, and per-job thinking-level forwarding.

## Watch tests

The tests ran in an Apple Watch Series 11 46mm simulator on watchOS 26.2 with Xcode 26.3-era tools.

Executed:

```sh
xcodebuild \
  -project RyougiWatch.xcodeproj \
  -scheme "RyougiWatch2.0 Watch App" \
  -destination "platform=watchOS Simulator,id=<simulator-id>" \
  -derivedDataPath .release/XcodeTestDerivedData \
  ARCHS=x86_64 \
  CODE_SIGNING_ALLOWED=NO \
  test
```

Result: 22/22 tests passed. This includes typewriter grapheme handling, streamed snapshots, final-text reconciliation, settings persistence, thinking-level filtering, notifications, configuration validation, and job restoration.

## Device-target build

Executed:

```sh
xcodebuild \
  -project RyougiWatch.xcodeproj \
  -scheme "RyougiWatch2.0 Watch App" \
  -configuration Release \
  -destination "generic/platform=watchOS" \
  -derivedDataPath .release/XcodeDeviceDerivedData \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  build
```

Result: unsigned Release build succeeded for arm64 and arm64_32 watchOS targets.

## Boundary

No signed app, IPA, provisioning profile, certificate, simulator result bundle, or derived-data directory is included in this source release.

The source snapshot was not installed on the maintainer's physical Watch during this release pass. Real-device signing, notification permission, connectivity, and display layout still depend on the user's Apple team and deployment.

## Source synchronization checks · 2026-12-05

The Windows check exercised the documented loopback Mock setup, the health endpoint, authenticated chat, and protection against overwriting an existing `.env`. The five release-structure tests and the general release audit passed.

The Windows run executed 22 Bridge tests and reported five failures across four test methods. Four failures across three streaming tests use an extensionless POSIX executable stub that Windows `shutil.which()` does not resolve. The database permissions test asserts POSIX mode bits. The failures also occur in the original v2.5.0 release attachment. This synchronization did not rerun the Xcode checks above. Use macOS or Linux with Node.js for the full Bridge suite.

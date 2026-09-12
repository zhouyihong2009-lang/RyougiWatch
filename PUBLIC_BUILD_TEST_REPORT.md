# Public Build Test Report

Date: 2026-09-09

## Verdict

PARTIAL — clean export and all available offline tests pass, but an Apple build and installation are not verified in this environment.

## Third-party simulation performed

1. Created a new temporary directory.
2. Copied only the public release candidate and removed its new `.git` directory.
3. Confirmed that `RyougiWatch/Config.local.xcconfig` and `Server/.env` were absent.
4. Ran the full release scanner from inside the clean export: PASS, 0 findings.
5. Ran all release-structure tests from inside the clean export: PASS, 10/10.
6. Ran Bridge tests against an ephemeral loopback server with every CLI/HTTP upstream mocked: PASS, 16/16.
7. Removed the temporary export after verification.

No real Bridge, Gateway, OpenClaw service, FRP endpoint, DNS name, or public network backend was contacted.

## Client configuration path verified

- A new user can enter a Bridge base URL and token in **Bridge 设置** without modifying source.
- The URL is stored in local preferences.
- The token is stored in Apple Keychain and is absent from plist, xcconfig, JSON templates, and Git.
- Missing configuration produces a local `BridgeConfigurationMissing` error and cannot fall back to a private endpoint.

## Xcode build and installation

NOT RUN. The available host is Linux and does not provide `xcodebuild`, Swift, Xcode, watchOS SDKs, a simulator, Apple signing, or Watch hardware. Consequently, the following claims remain unverified:

- compilation of `RyougiWatch`;
- compilation and embedding of `RyougiWatch2.0 Watch App` in `RyougiWatch2.0`;
- simulator or device installation;
- runtime rendering of the Theme settings UI;
- Keychain behavior on a real Watch.

The Xcode project was statically checked: all four Theme source files are referenced by both Watch source phases, object identifiers are unique, all four generated display-name settings use `Watch AI`, no Team ID or signing identity is committed, and all plist/JSON/asset metadata parses successfully.

## Required macOS release gate

Before GitHub publication, run on a compatible Mac without adding a private config file to Git:

```sh
xcodebuild -project RyougiWatch.xcodeproj -scheme RyougiWatch -sdk watchsimulator CODE_SIGNING_ALLOWED=NO build
xcodebuild -project RyougiWatch.xcodeproj -scheme "RyougiWatch2.0 Watch App" -sdk watchsimulator CODE_SIGNING_ALLOWED=NO build
```

If Xcode does not expose shared schemes, open the project, allow automatic scheme creation, and build the two actual Watch targets. Record the Xcode and SDK versions and rerun the secret scanner after deleting DerivedData/build output.

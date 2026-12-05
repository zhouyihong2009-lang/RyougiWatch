**English** · [简体中文](README.zh-CN.md)

# RyougiWatch

**Bring your self-hosted AI assistant to Apple Watch.** Ask a question from your wrist and read the answer as it arrives when using OpenClaw Gateway mode.

[Try the Bridge locally](#try-the-bridge) · [Build the Watch app](#build-the-watch-app) · [Download source](https://github.com/zhouyihong2009-lang/RyougiWatch/releases)

## What you can do

- **Read replies as they arrive.** OpenClaw Gateway mode streams text through the Bridge. The Watch can resume by polling the same job if the stream disconnects.
- **Read at your own pace.** Choose character-by-character, chunked, or full-reply display under **History → Settings (设置)**. Set the typing speed, text size, and optional on-device completion reminders there.
- **Use your own backend.** The Python Bridge can connect to OpenClaw Gateway, OpenClaw CLI, or a compatible HTTP backend. Mock mode runs without an AI backend.

```text
Apple Watch ── HTTPS ──> Python Bridge ──> Your AI backend
```

## Try the Bridge

On a computer with Python 3.9 or later, follow the [local Mock quickstart](Server/README.md#local-mock-quickstart). It starts a loopback-only Bridge and sends an authenticated chat request. You can try it without an Apple Watch, Xcode, Node.js, or an OpenClaw installation.

## Build the Watch app

1. On a Mac, open `RyougiWatch.xcodeproj` in Xcode. Use the `RyougiWatch2.0 Watch App` scheme and a watchOS 26.2 SDK or newer. The project also declares watchOS 9.0 for the older `RyougiWatch` target. The verification record covers the 26.2 scheme.
2. If you plan to install on a device, select your Apple Development Team and replace the example bundle identifiers with your own.
3. Set up a Bridge the Watch or simulator can reach. Keep the Bridge and Gateway bound to loopback on the server and give the Watch an HTTPS endpoint for the Bridge. For a first Watch test, the Bridge can stay in Mock mode.
4. Copy `RyougiWatch/Config.example.xcconfig` to `RyougiWatch/Config.local.xcconfig`. In the copy, set `APP_ENVIRONMENT = production`, replace the hostname in `BRIDGE_PRODUCTION_BASE_URL` with your own, and set `BRIDGE_TOKEN` to the same value as on the Bridge. Keep the `https:/$()/` syntax in the xcconfig. The startup check requires a valid HTTPS production URL and token, including on Debug builds.
5. Build and run the Watch scheme. Use **History → Settings (设置) → Startup diagnostics (启动自检)** to check the connection, then send a message.

The local xcconfig is ignored by Git. This version embeds the token in the built app, so keep the build private. Read the [credential and distribution guidance](SECURITY.md#distribution-boundary) before sharing any binary.

## Connect OpenClaw

Choose `openclaw-gateway` for streamed OpenClaw replies. It requires Node.js and an OpenClaw installation with a compatible Gateway runtime. The app offers thinking levels reported by your Bridge when the backend supports them. See the [Bridge guide](Server/README.md#choose-a-backend) for setup and other modes.

## Release and verification

The project version is **2.5.0**. Downloads contain source code for building in Xcode. The original v2.5.0 verification record covers the watchOS 26.2 simulator and an unsigned device-target build. A signed installation on a physical Watch still needs verification. See the [release notes](RELEASE_NOTES_v2.5.0.md) and [verification record](VERIFICATION.md).

If you try RyougiWatch, share your watchOS version, backend mode, and what worked or got in your way in [GitHub Issues](https://github.com/zhouyihong2009-lang/RyougiWatch/issues). Use the [security reporting instructions](SECURITY.md#reporting) for sensitive reports.

[MIT License](LICENSE) · [Asset notice](ASSET-NOTICE.md)

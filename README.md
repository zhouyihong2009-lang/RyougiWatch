# RyougiWatch

RyougiWatch is a native watchOS client for a self-hosted AI assistant. It pairs with a small Python Bridge and can use OpenClaw Gateway, a compatible HTTP backend, or an OpenAI-compatible Chat Completions endpoint.

Version 2.5.2 is a source release. There is no prebuilt signed app or IPA in the release; build the project in Xcode with your own Apple Development Team and bundle identifier.

[简体中文说明](README.zh-CN.md)

## Features

- Five persistent watchOS accent themes with matching surfaces and controls.
- Compact layouts for chat, history, and text entry on small Watch screens.
- Streamed replies with typewriter, chunked, and complete display modes.
- Adjustable typewriter speed and chat text size.
- Photo selection, preview, upload, conversation history, and retry for retryable failures.
- Bridge capability discovery for asynchronous jobs, image input, thinking levels, direct models, and image-capable models.
- Clear errors when the Bridge or selected model does not support image input.
- Friendly model labels for DeepSeek Flash and DeepSeek V4 Pro, plus Bridge-advertised direct model names.
- Runtime Bridge URL and token pairing. The URL is stored locally and the token is stored in the Apple Watch Keychain.
- Optional OpenAI-compatible direct routing and built-in DeepSeek routing in the Bridge.
- Local conversation history, startup diagnostics, reply notifications, and error details.
- Basic Markdown paragraphs and inline formatting, fenced code blocks, and some block-level LaTeX.
- Request, preview, save, create, forward, and share UTF-8 text attachments up to 4 KiB.
- Stacked fractions, nested fractions, common LaTeX symbols and scripts in display math. Long equations can scroll horizontally.
- A separate RyougiCodex page for an optional OpenClaw action agent, with live skills and plugins, tool activity, and upstream reasoning summaries.
- Per-model reasoning controls, custom personas for direct models, and **Reply again** with the current model.
- A built-in Markdown and plain-text reader, incoming image previews, and optional Bridge web search.

For agent, search, model-provider, and file-delivery setup, see [Bridge setup](Server/README.md).

## Simulator screenshots

| Rich reply | Composer | Attachment sharing |
| --- | --- | --- |
| ![Markdown and display math](docs/screenshots/rich-reply.png) | ![Photo and attachment controls](docs/screenshots/composer.png) | ![System share sheet for a demo text file](docs/screenshots/attachment.png) |

These captures use synthetic sample content on a 42 mm watchOS simulator.

## Architecture

```text
Apple Watch app
    |
    | HTTPS + Bearer token
    v
Python Bridge
    |
    +-- OpenClaw Gateway WebSocket, streamed
    +-- Compatible HTTP backend
    +-- Direct HTTPS Chat Completions SSE
    +-- Mock backend
```

The Bridge listens on loopback by default. Expose only the Bridge through a private HTTPS tunnel or reverse proxy; do not expose the OpenClaw Gateway port directly.

## Requirements

- macOS with Xcode and the watchOS SDK.
- Python 3.9 or newer for the Bridge.
- Node.js and a compatible OpenClaw installation only for OpenClaw Gateway mode.
- Your own Apple Development Team and Bundle Identifier for installation on a physical Watch.

The main scheme targets watchOS 26.2. The older `RyougiWatch` target targets watchOS 10.0 or later.

## Build the Watch app

1. Open `RyougiWatch.xcodeproj` in Xcode.
2. Select the `RyougiWatch2.0 Watch App` scheme or the older target that matches your SDK.
3. Select your Apple Development Team.
4. Replace `org.example.ryougiwatch.standalone` or the other example bundle identifiers with identifiers you own.
5. Build and install the app on your Watch or simulator.

No team ID, certificate, provisioning profile, private signed app, or personal bundle identifier is included in this repository.

## Configure the app at runtime

After installation, open:

```text
History → Settings → Bridge Pairing
```

Enter the full HTTPS base URL of your own Bridge and the same `BRIDGE_TOKEN` configured on that Bridge. The app appends `/health`, `/v1/chat/jobs`, and other API paths to this base URL.

The token is stored in the watchOS Keychain. The URL is stored in app-local preferences. Public defaults contain no remote endpoint or token.

Build-time defaults remain optional:

```sh
cp RyougiWatch/Config.example.xcconfig RyougiWatch/Config.local.xcconfig
```

`Config.local.xcconfig` is ignored by Git. Runtime pairing is the normal path for a source release; do not embed a shared credential in a distributed binary.

## Start the Bridge

```sh
cd Server
cp config.example.env .env
python3 -c 'import secrets; print(secrets.token_urlsafe(32))'
```

Put the generated value in `Server/.env` as `BRIDGE_TOKEN`, then run:

```sh
./start.sh
```

Mock mode works without an AI backend. For real responses, set `MOCK_MODE=false` and choose an upstream in `.env`.

OpenClaw Gateway streaming example:

```text
MOCK_MODE=false
OPENCLAW_MODE=openclaw-gateway
OPENCLAW_CHAT_ONLY=true
OPENCLAW_AGENT=<your dedicated chat agent ID>
OPENCLAW_SDK_ROOT=<your OpenClaw installation directory>
OPENCLAW_GATEWAY_HOST=127.0.0.1
OPENCLAW_GATEWAY_PORT=18789
OPENCLAW_GATEWAY_TOKEN=<your private Gateway token>
OPENCLAW_THINKING_LEVELS=off,high,max
```

The Watch only displays thinking levels advertised by `GET /health`. See [Bridge setup](Server/README.md) for the chat-only agent configuration and migration from CLI mode.

## Direct models and photos

The optional direct route accepts any HTTPS Chat Completions SSE endpoint that follows the expected protocol:

```dotenv
DIRECT_URL=https://provider.example/v1/chat/completions
DIRECT_API_KEY=<your private provider key>
DIRECT_MODELS=vendor/fast,vendor/vision
DIRECT_IMAGE_MODELS=vendor/vision
DIRECT_PROMPT_FILE=direct-prompt.example.txt
DIRECT_TIMEOUT_SECONDS=60
DEEPSEEK_API_KEY=
```

Set `DEEPSEEK_API_KEY` to advertise DeepSeek Flash and DeepSeek V4 Pro. Set `DIRECT_IMAGE_MODELS` only for models you have verified accept image input. A copied photo is compressed to JPEG and checked against the Bridge size limit.

The Bridge publishes visual capability, direct model IDs, image-capable model IDs, and thinking levels through `GET /health`. The Watch validates the selected route before sending a photo and shows an explicit unsupported-image error when the Bridge or model cannot accept it.

`Server/direct-prompt.example.txt` is a generic system prompt example. Replace it with your own prompt when deploying a direct provider.

## Text attachments

Enable **Request text attachment** in the composer to request a fenced file. Replies with a valid `file:filename.txt` fence show an attachment card. Save it to the library or open the watchOS share sheet. From **History → Attachments**, create a file or forward a saved one with an optional instruction. Attachments hold up to 4 KiB of UTF-8 content.

## Streaming and local history

The Bridge emits one JSON snapshot per Server-Sent Event. If the stream disconnects, the Watch can resume by polling the same job ID. Completed results replace the temporary partial reply, and retryable failures can use the original request and photo again.

Conversation history is stored on the Watch. The Bridge stores asynchronous job data for recovery and retention; see [Server/README.md](Server/README.md) for API and deployment details.

## Tests

```sh
python3 -m unittest discover -s Server -p 'test_*.py' -v
python3 scripts/audit_release.py
```

Run the Watch tests with the `RyougiWatch2.0 Watch App` scheme in Xcode and a compatible watchOS simulator.

## Security and privacy

The Bridge requires a Bearer token on chat endpoints, compares it in constant time, limits request sizes, and keeps upstream services on loopback. Logs, health responses, and diagnostics omit credentials and message bodies.

Use a new random token for each Bridge. Keep `Server/.env` and private xcconfig files out of source control. See [SECURITY.md](SECURITY.md) for reporting and deployment guidance.

## Release

The current public version is `v2.5.2`. See [CHANGELOG.md](CHANGELOG.md) and [RELEASE_NOTES_v2.5.2.md](RELEASE_NOTES_v2.5.2.md).

## License

MIT. See [LICENSE](LICENSE).

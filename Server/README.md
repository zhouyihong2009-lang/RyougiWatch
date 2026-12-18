# RyougiWatch Bridge

## Quick start

Python 3.9 or later is required. Mock and HTTP modes use the Python standard library. Gateway mode additionally uses Node.js and the Gateway runtime from the operator's OpenClaw installation.

1. Copy `config.example.env` to `.env` and restrict access to that file. Generate a local token with `python3 -c 'import secrets; print(secrets.token_urlsafe(32))'` and set `BRIDGE_TOKEN`. Enter that token as the Bearer token in the watch pairing screen.
2. Run `./start.sh --check-config` and then `./start.sh`. On Windows use `start.ps1` with the same arguments. Mock mode returns local test replies. Only explicitly configured provider routes contact a model.
3. For a watch on another device, configure the watch client with the HTTPS base URL for your own Bridge reverse proxy or private network endpoint. The Bridge binds to loopback by default. Keep the upstream credentials on the Bridge and use a separate Bridge pairing token.

The config check validates local settings and prompt readability. It makes no requests and creates no conversation database.

## OpenClaw chat

Use a dedicated chat-only OpenClaw agent with general-purpose tools, command directives, media automation, and external delivery disabled upstream. The optional file delivery tool below is a narrow exception. Confirm that policy before setting `MOCK_MODE=false` and `OPENCLAW_CHAT_ONLY=true`. The latter records the operator's configuration choice. OpenClaw applies the agent's tool policy.

- `OPENCLAW_MODE=http` uses an operator-configured HTTP(S) adapter. Set `OPENCLAW_HTTP_URL` to a fixed endpoint that accepts a JSON POST with `message` and `session_id` and returns a JSON `reply` string. Add `OPENCLAW_HTTP_TOKEN` for Bearer authentication if the adapter requires it. Use TLS outside loopback. This transport returns completed text and has no OpenClaw photo route.
- `OPENCLAW_MODE=openclaw-gateway` uses the OpenClaw Gateway runtime. Set `OPENCLAW_SDK_ROOT` to the installed OpenClaw package directory containing its `package.json`, `OPENCLAW_AGENT` to the dedicated agent ID, and `OPENCLAW_GATEWAY_TOKEN` to your own loopback Gateway token. Adjust the loopback port and the advertised `OPENCLAW_THINKING_LEVELS` to match your installation. This transport supports streamed jobs, phase notifications, and Gateway JPEG attachments.
- Former CLI deployments can migrate to either transport. Legacy `POST /chat` still returns a completed reply. On Gateway it uses the same fixed `chat.send` RPC as asynchronous jobs.

Gateway chat accepts text and validated JPEGs and disables delivery in its chat RPC. The Bridge can load the trusted, locally installed Gateway SDK. It launches only its fixed Node.js transport helper with a minimal environment. Gateway session messages beginning with command prefixes are rejected. The upstream agent policy must also disable command handling. Keep the Gateway on loopback and its credentials separate from the watch token.

## OpenAI-compatible and DeepSeek relays

For an OpenAI-compatible provider, set the full HTTPS `DIRECT_URL` for Chat Completions, the `DIRECT_API_KEY`, and the comma-separated `DIRECT_MODELS`. Use the exact provider model IDs. If your upstream accepts images on specific IDs, list those IDs in `DIRECT_IMAGE_MODELS`. The watch learns advertised models from `/health`. It gets a distinct error if an explicitly chosen model cannot accept a JPEG.

For the built-in DeepSeek route, provide `DEEPSEEK_API_KEY`. It uses the official DeepSeek Chat Completions endpoint and the source version's `deepseek-flash` and `deepseek-v4-pro` IDs. The source version advertises JPEG support for `deepseek-flash`. Provider support depends on the configured service and model. Both relays use the general-purpose system prompt in `direct-prompt.example.txt` by default. Set `DIRECT_PROMPT_FILE` to an absolute path outside the source checkout for your own UTF-8 prompt. For OpenClaw, configure the dedicated agent's persona on its own host.

## Manage providers from the Watch

1. Generate a separate random `BRIDGE_PROVIDER_ADMIN_TOKEN`, set it in the Bridge's private `.env`, and restart the Bridge. Use HTTPS between the watch and any non-loopback Bridge.
2. In **Settings → Model providers**, unlock with this token. Add a provider name, API base URL, API key, and at least one model. The key is sent to the Bridge for storage; it is never returned by the settings API. A URL change requires entering the key again. Keep `BRIDGE_DATA_DIR/providers.json` private (mode `0600` where POSIX permissions apply). The ordinary pairing token alone cannot manage providers.
3. The compatible protocol uses streaming `POST /chat/completions`; DeepSeek has its own thinking fields. **Read upstream models** queries `GET /models`. Many providers do not advertise reasoning levels, so add IDs and explicitly supported levels manually if necessary. Choose the model and effort in Settings. **Upstream default** sends no reasoning setting. Native Anthropic Messages and Gemini GenerateContent endpoints are not supported; use an OpenAI-compatible endpoint when available.

Managed URLs must be public HTTPS on port 443. The Bridge checks and pins the DNS addresses for each connection, verifies TLS, follows no redirects, and does not share conversation history across managed model routes. Environment-configured models continue to work unchanged.

## RyougiCodex, search and reasoning

- In Gateway mode, set `OPENCLAW_ACTION_AGENT` to a dedicated agent ID separate from `OPENCLAW_AGENT`. Enable Agent mode on the Watch. Review that agent’s workspace and tool permissions in OpenClaw, since connected clients can ask it to run those tools. When Agent mode is disabled, ordinary chat uses the separate chat agent.
- Opening the extensions list queries Gateway for installed skills and plugins. The action agent runs with its configured tool permissions. Activity comes from Gateway events, and the reasoning panel displays summaries supplied by the upstream.
- To return files from RyougiCodex, configure the file-delivery plugin below and set `RYOUGI_WATCH_ACTION_AGENT_ID` in the Gateway environment to the same action agent ID. Images can be previewed on the Watch, and text files up to 256 KiB can be opened in the built-in reader (UTF-8 or BOM-marked UTF-16).
- To enable the Watch’s Bridge search option for both OpenClaw and direct models, set `BRAVE_SEARCH_API_KEY` or opt into `BRIDGE_SEARCH_BING_RSS=true`. The Bridge sends the current query to the configured search provider and supplies results with sources to the model. Configure native OpenClaw search separately in the Gateway.
- The app lists model-specific effort levels supplied by the upstream. If a direct provider omits this metadata, select or enter an effort that the provider supports. **Upstream default** omits the setting. Custom personas apply to direct models.

## Agent file delivery

1. Set a distinct `BRIDGE_AGENT_UPLOAD_TOKEN` in the Bridge's private `.env` and give the same token only to the file-delivery plugin or trusted HTTP adapter. Restart the Bridge. Do not expose `/v1/agent/files/` through a public proxy when the Agent is local.
2. For OpenClaw Gateway, install the local plugin under [openclaw-watch-files](openclaw-watch-files) with `openclaw plugins install /absolute/path/to/Server/openclaw-watch-files`. Allow-list the plugin per your OpenClaw settings, and allow only the optional tool `ryougi_watch_send_file` for the dedicated Watch agent (in addition to any explicitly reviewed, non-privileged generation workflow). The plugin also requires `RYOUGI_WATCH_AGENT_ID` matching `OPENCLAW_AGENT`, `RYOUGI_WATCH_AGENT_OUTPUT_DIR` set to a real, dedicated, private directory owned by the Gateway service (mode `0700`, no symlink path components), and optionally `RYOUGI_WATCH_BRIDGE_PORT` (default `8787`). Put these in the Gateway service's private environment and restart it. No shell or broad filesystem permissions are required by this tool. A trusted workflow must prepare the file in that directory; the plugin does not generate files. Retain or prune the prepared files independently.
3. In the Watch composer choose **Request attachment → File attachment**. OpenClaw receives a per-turn delivery ID in its message. The Agent calls the tool with that ID and the prepared filename. Returned files are listed alongside text, or on their own. Download and share them from the reply. Transfer is independent of file extension: an EXE, for example, is an inert downloadable file, not a program the Watch can run.

For a trusted HTTP adapter, the Bridge adds `watch_file_delivery_id` to the incoming job JSON. Before replying, POST raw bytes to the Bridge's local `/v1/agent/files/<delivery-id>` using `Authorization: Bearer <agent-upload-token>` and `X-Filename-B64: <standard base64 of the UTF-8 filename>`. Send one POST per file, accept only HTTP 201, and reply with the regular `reply` JSON property, or `{"attachments_only":true}` for a file-only response. The Bridge never retrieves paths or links from replies. Raw attachments are not supported by direct Chat Completions or the legacy `/chat` endpoint.

Each file is capped at 10 MiB, with at most six files and 30 MiB per reply, and 256 MiB total on the Bridge. The original bytes persist until the associated job expires (48 hours by default). Downloaded copies stay on the Watch until manually removed or their chat messages are pruned or deleted. Back up the Bridge's private data accordingly.

## Watch API

- `GET /health` enables discovery and advertises capabilities, thinking levels, and configured model IDs.
- The pairing token authenticates `GET /v1/capabilities`, `GET /v1/diagnostics`, `POST /chat`, `POST /v1/chat/jobs`, and the job status and events endpoints `GET /v1/chat/jobs/<id>` and `GET /v1/chat/jobs/<id>/events`.
- Asynchronous jobs retain their identifiers and results across restarts. A retry reuses the original request data. The event subscriber can reconnect or poll the same job. Bridge results can contain ordinary Markdown, fenced code, display math, and text attachments.
- The watch sends a text attachment inside the `message` string with a UTF-8 JSON object containing `filename` and `content`. A reply can include a standalone Markdown fence whose info string is `file:filename.txt`. The watch interprets it as an attachment, with a limit of 4 KiB of UTF-8 file content. Use a longer fence when its contents include backticks. The Bridge preserves the payload and reply text through poll and stream responses.
- The Bridge stores conversation content and photos for asynchronous jobs in its private SQLite data directory. Use a dedicated account and restrict access to the data directory and `.env`.

## Linux service and tests

The optional systemd template expects a dedicated `ryougi-bridge` account and the files under `/opt/ryougiwatch/Server`. Put `.env` at that location with restricted permissions and set `BRIDGE_DATA_DIR=/var/lib/ryougiwatch-bridge`. This matches the service's state directory. In Gateway mode, make the locally installed SDK readable to the service account outside protected home directories. Adjust the template to your system and install it through your normal service manager. Use the config check and authenticated diagnostics to verify startup without sending a model request.

From this directory, run `python3 -B -m unittest -v`. The suite uses loopback HTTP/SSE and a fake Gateway SDK. It exercises Bridge behavior with synthetic credentials and fixtures.

## 中文部署说明

1. 安装 Python 3.9 或以上版本。将 `config.example.env` 复制为 `.env` 并限制文件访问权限。用 `python3 -c 'import secrets; print(secrets.token_urlsafe(32))'` 生成自己的 `BRIDGE_TOKEN`。
2. 运行 `./start.sh --check-config` 本地校验，再运行 `./start.sh`。Windows 可运行 `start.ps1`。默认是本地 Mock。跨设备连接时，使用自己的 HTTPS 反向代理或私有网络服务，在手表客户端配置 Bridge 基础 URL，再在配对界面填 Token。
3. OpenClaw 请使用专用聊天 agent，并在上游关闭工具、命令、媒体自动化与外部投递。完成上游配置后设置 `OPENCLAW_CHAT_ONLY=true` 和 `MOCK_MODE=false`。普通 HTTP 模式填写上游 URL 和 Token。Gateway 模式需安装 Node.js，并填写 OpenClaw 安装目录、专用 agent ID 和回环 Gateway Token。Gateway 支持流式回复与照片。
4. OpenAI 兼容直连填写完整 HTTPS Chat Completions 地址、API Key、规范模型 ID 及可选的视觉模型 ID。DeepSeek 使用单独的 `DEEPSEEK_API_KEY`。可通过 `DIRECT_PROMPT_FILE` 设定自己的 UTF-8 人格文件。默认示例为通用人格。
5. 文本附件沿用手表协议。发给模型时，附件位于 `message` 内的 UTF-8 JSON。回复中的独立 `file:文件名.txt` Markdown 围栏由手表解析。Bridge 保留原文与换行，单份附件上限由手表设为 4 KiB。
6. Linux 可按上文手动配置 systemd 样例。安装后可检查 `/health` 与需要认证的 `/v1/diagnostics`。运行 `python3 -B -m unittest -v` 可执行本地模拟测试。
7. 新增模型供应商：在新版 Bridge 的私密配置中设置独立的 `BRIDGE_PROVIDER_ADMIN_TOKEN`。重启后，在手表「设置 → 模型供应商」用该令牌解锁，填写上游 HTTPS 基础地址、API Key 和模型。可读取 `/models` 或手动填写模型 ID；没有明确能力信息就保留上游默认。任意原生 API 不会自动兼容，目前支持流式 OpenAI 兼容 Chat Completions 和 DeepSeek 对应字段。
8. Agent 文件附件：配置独立的 `BRIDGE_AGENT_UPLOAD_TOKEN`，部署上文的 OpenClaw 文件投递插件（HTTP 适配器则按协议接入），并只为专用 Agent 开启必要的投递权限。插件从专用目录发送已准备好的文件，不负责生成文件，也不执行文件。手表选择「请求附件 → 文件附件」，收到后可下载和分享 MP3、PDF、EXE 等任意格式，单个上限 10 MiB。文本附件继续可用。

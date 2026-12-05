# RyougiWatch Bridge

## Quick start

Python 3.9 or later is required. Mock and HTTP modes use the Python standard library. Gateway mode additionally uses Node.js and the Gateway runtime from the operator's OpenClaw installation.

1. Copy `config.example.env` to `.env` and restrict access to that file. Generate a local token with `python3 -c 'import secrets; print(secrets.token_urlsafe(32))'` and set `BRIDGE_TOKEN`. Enter that token as the Bearer token in the watch pairing screen.
2. Run `./start.sh --check-config` and then `./start.sh`. On Windows use `start.ps1` with the same arguments. Mock mode returns local test replies. Only explicitly configured provider routes contact a model.
3. For a watch on another device, configure the watch client with the HTTPS base URL for your own Bridge reverse proxy or private network endpoint. The Bridge binds to loopback by default. Keep the upstream credentials on the Bridge and use a separate Bridge pairing token.

The config check validates local settings and prompt readability. It makes no requests and creates no conversation database.

## OpenClaw chat

Use a dedicated chat-only OpenClaw agent with tools, command directives, media automation, and outbound delivery disabled upstream. Confirm that policy before setting `MOCK_MODE=false` and `OPENCLAW_CHAT_ONLY=true`. The latter records the operator's configuration choice. OpenClaw applies the agent's tool policy.

- `OPENCLAW_MODE=http` uses an operator-configured HTTP(S) adapter. Set `OPENCLAW_HTTP_URL` to a fixed endpoint that accepts a JSON POST with `message` and `session_id` and returns a JSON `reply` string. Add `OPENCLAW_HTTP_TOKEN` for Bearer authentication if the adapter requires it. Use TLS outside loopback. This transport returns completed text and has no OpenClaw photo route.
- `OPENCLAW_MODE=openclaw-gateway` uses the OpenClaw Gateway runtime. Set `OPENCLAW_SDK_ROOT` to the installed OpenClaw package directory containing its `package.json`, `OPENCLAW_AGENT` to the dedicated agent ID, and `OPENCLAW_GATEWAY_TOKEN` to your own loopback Gateway token. Adjust the loopback port and the advertised `OPENCLAW_THINKING_LEVELS` to match your installation. This transport supports streamed jobs, phase notifications, and Gateway JPEG attachments.
- Former CLI deployments can migrate to either transport. Legacy `POST /chat` still returns a completed reply. On Gateway it uses the same fixed `chat.send` RPC as asynchronous jobs.

Gateway chat accepts text and validated JPEGs and disables delivery in its chat RPC. The Bridge can load the trusted, locally installed Gateway SDK. It launches only its fixed Node.js transport helper with a minimal environment. Gateway session messages beginning with command prefixes are rejected. The upstream agent policy must also disable command handling. Keep the Gateway on loopback and its credentials separate from the watch token.

## OpenAI-compatible and DeepSeek relays

For a compatible provider such as TokenFlux, set the full HTTPS `DIRECT_URL` for Chat Completions, the `DIRECT_API_KEY`, and the comma-separated `DIRECT_MODELS`. Use the exact provider model IDs. If your upstream accepts images on specific IDs, list those IDs in `DIRECT_IMAGE_MODELS`. The watch learns advertised models from `/health`. It gets a distinct error if an explicitly chosen model cannot accept a JPEG.

For the built-in DeepSeek route, provide `DEEPSEEK_API_KEY`. It uses the official DeepSeek Chat Completions endpoint and the source version's `deepseek-flash` and `deepseek-v4-pro` IDs. The source version advertises JPEG support for `deepseek-flash`. Provider support depends on the configured service and model. Both relays use the general-purpose system prompt in `direct-prompt.example.txt` by default. Set `DIRECT_PROMPT_FILE` to an absolute path outside the source checkout for your own UTF-8 prompt. For OpenClaw, configure the dedicated agent's persona on its own host.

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
4. TokenFlux 等兼容直连填写完整 HTTPS Chat Completions 地址、API Key、规范模型 ID 及可选的视觉模型 ID。DeepSeek 使用单独的 `DEEPSEEK_API_KEY`。可通过 `DIRECT_PROMPT_FILE` 设定自己的 UTF-8 人格文件。默认示例为通用人格。
5. 文本附件沿用手表协议。发给模型时，附件位于 `message` 内的 UTF-8 JSON。回复中的独立 `file:文件名.txt` Markdown 围栏由手表解析。Bridge 保留原文与换行，单份附件上限由手表设为 4 KiB。
6. Linux 可按上文手动配置 systemd 样例。安装后可检查 `/health` 与需要认证的 `/v1/diagnostics`。运行 `python3 -B -m unittest -v` 可执行本地模拟测试。

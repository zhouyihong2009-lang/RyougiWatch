# RyougiWatch

RyougiWatch 是面向自托管 AI 助手的原生 watchOS 客户端。它通过轻量 Python Bridge 连接 OpenClaw Gateway、兼容 HTTP 后端或 OpenAI 兼容的 Chat Completions 服务。

2.5.2 是源码版本，不包含预签名 App、IPA 或个人安装包。安装到实体手表时，请使用你自己的 Apple Development Team 和 Bundle Identifier 在 Xcode 中构建。

[English](README.md)

## 功能

- 五种可持久化的 watchOS 主题配色，消息、按钮和页面表面会同步变化。
- 针对小屏优化的聊天、历史和输入布局。
- 流式回复，以及逐字、分段、整条三种显示方式。
- 可调逐字速度和聊天字号。
- 照片选择、预览、发送、聊天历史保留和可重试失败。
- Bridge 会公布异步任务、图片输入、思考档位、直连模型和图片模型能力。
- Bridge 或模型不支持图片时，App 会给出明确错误，而不是静默失败。
- DeepSeek Flash、DeepSeek V4 Pro 和 Bridge 公布的直连模型会使用清晰的显示名称。
- 可在 App 内配置自己的 Bridge URL 和配对 Token；Token 保存在 Apple Watch 钥匙串。
- Bridge 支持可选的 OpenAI 兼容直连和内置 DeepSeek 路由。
- 本地对话历史、启动自检、完成提醒和错误详情。
- 基础 Markdown 段落与行内格式、围栏代码块和部分块级 LaTeX。
- 支持请求、预览、保存、新建、转发和分享最多 4 KiB 的 UTF-8 文本附件。
- 块级公式中的分式上下排版，支持嵌套分式、常用符号和上下标，长公式可横向滚动。
- 独立的 RyougiCodex 页面可连接专用 OpenClaw Agent，实时读取扩展并查看工具事件和上游思考摘要。
- 支持按模型调节思考强度、设置外接模型人格，以及用当前模型重新回复。
- 内置 Markdown 和纯文本阅读器，支持收到图片后预览及可选的 Bridge 联网搜索。

Agent、联网搜索、模型供应商和文件投递的配置见 [Bridge 部署说明](Server/README.md)。

## 模拟器截图

| 富文本回复 | 消息输入 | 附件分享 |
| --- | --- | --- |
| ![Markdown 与块级公式](docs/screenshots/rich-reply.png) | ![照片和附件入口](docs/screenshots/composer.png) | ![演示文本的系统分享面板](docs/screenshots/attachment.png) |

截图来自 42 毫米手表模拟器，使用合成测试内容。

## 架构

```text
Apple Watch App
    |
    | HTTPS + Bearer Token
    v
Python Bridge
    |
    +-- OpenClaw Gateway WebSocket 流式连接
    +-- 兼容 HTTP 后端
    +-- HTTPS Chat Completions 直连 SSE
    +-- Mock 后端
```

Bridge 默认只监听回环地址。通过私有 HTTPS 隧道或反向代理只公开 Bridge，不要把 OpenClaw Gateway 端口直接暴露到公网。

## 环境要求

- 装有 Xcode 和 watchOS SDK 的 macOS。
- Python 3.9 或更高版本。
- 仅 OpenClaw Gateway 模式需要 Node.js 和兼容的 OpenClaw 安装。
- 安装到实体手表需要你自己的 Apple Development Team 和 Bundle Identifier。

主 Scheme 面向 watchOS 26.2。较早的 `RyougiWatch` target 的最低部署版本为 watchOS 10.0。

## 构建 Watch App

1. 用 Xcode 打开 `RyougiWatch.xcodeproj`。
2. 选择 `RyougiWatch2.0 Watch App` Scheme，或符合你 SDK 的较早 target。
3. 选择你的 Apple Development Team。
4. 将 `org.example.ryougiwatch.standalone` 等示例 Bundle Identifier 改成你拥有的标识。
5. 构建并安装到手表或模拟器。

仓库不包含 Team ID、证书、描述文件、私用签名 App 或个人 Bundle Identifier。

## 在 App 内配置

安装后打开：

```text
历史 → 设置 → Bridge 配对
```

输入你自己的 Bridge HTTPS 基础地址，以及与 Bridge 相同的 `BRIDGE_TOKEN`。App 会在该地址后追加 `/health`、`/v1/chat/jobs` 等 API 路径。

Token 会写入 watchOS 钥匙串，URL 保存在本机偏好设置。公开发布默认不含远程端点或 Token。

仍可使用可选的构建期默认值：

```sh
cp RyougiWatch/Config.example.xcconfig RyougiWatch/Config.local.xcconfig
```

`Config.local.xcconfig` 已被 Git 忽略。正式使用时优先通过 App 配对，不要把共享凭据写入分发给多人的二进制。

## 启动 Bridge

```sh
cd Server
cp config.example.env .env
python3 -c 'import secrets; print(secrets.token_urlsafe(32))'
```

将生成值填入 `Server/.env` 的 `BRIDGE_TOKEN`，然后运行：

```sh
./start.sh
```

Mock 模式无需 AI 后端即可测试。使用真实回复时，将 `MOCK_MODE=false` 并在 `.env` 中选择后端。

OpenClaw Gateway 流式示例：

```text
MOCK_MODE=false
OPENCLAW_MODE=openclaw-gateway
OPENCLAW_CHAT_ONLY=true
OPENCLAW_AGENT=<你的专用聊天 agent ID>
OPENCLAW_SDK_ROOT=<你的 OpenClaw 安装目录>
OPENCLAW_GATEWAY_HOST=127.0.0.1
OPENCLAW_GATEWAY_PORT=18789
OPENCLAW_GATEWAY_TOKEN=<你的私密 Gateway Token>
OPENCLAW_THINKING_LEVELS=off,high,max
```

Watch 只显示 `GET /health` 实际公布的思考档位。专用聊天 agent 的配置和旧 CLI 模式迁移步骤见 [Bridge 说明](Server/README.md)。

## 直连模型与照片

可选直连路由接受遵循预期协议的 HTTPS Chat Completions SSE 服务：

```dotenv
DIRECT_URL=https://provider.example/v1/chat/completions
DIRECT_API_KEY=<你的私密服务密钥>
DIRECT_MODELS=vendor/fast,vendor/vision
DIRECT_IMAGE_MODELS=vendor/vision
DIRECT_PROMPT_FILE=direct-prompt.example.txt
DIRECT_TIMEOUT_SECONDS=60
DEEPSEEK_API_KEY=
```

填写 `DEEPSEEK_API_KEY` 后，Bridge 会公布 DeepSeek Flash 和 DeepSeek V4 Pro。仅把已经验证支持图片输入的模型写入 `DIRECT_IMAGE_MODELS`。App 发送前会压缩照片并检查 Bridge 大小限制。

Bridge 通过 `GET /health` 公布视觉能力、直连模型、图片模型和思考档位。Watch 会在发送照片前检查当前路由；Bridge 或模型不支持时会显示明确提示。

`Server/direct-prompt.example.txt` 是全新的通用系统提示词示例。部署直连服务时应替换为你自己的提示词。

## 文本附件

在输入页开启 **请求文本附件**。回复中的有效围栏 `file:文件名.txt` 会显示为附件卡片，可以保存到本地或打开 watchOS 系统分享面板。在 **历史 → 附件** 可新建文本，也可为已保存的附件添加可选说明后转发。每份附件可容纳最多 4 KiB 的 UTF-8 内容。

## 流式显示与历史

Bridge 在每个 Server-Sent Event 中发送一份完整 JSON 任务快照。连接中断后，Watch 会用同一个任务 ID 继续轮询。完成结果会替换临时正文；可重试的失败可以沿用原请求和照片再次尝试。

对话历史保存在 Watch 本地。Bridge 会为异步任务保留恢复数据和到期清理；API 与部署细节见 [Server/README.md](Server/README.md)。

## 测试

```sh
python3 -m unittest discover -s Server -p 'test_*.py' -v
python3 scripts/audit_release.py
```

在 Xcode 中使用 `RyougiWatch2.0 Watch App` Scheme 和兼容的 watchOS 模拟器运行 Watch 测试。

## 安全与隐私

Bridge 使用 Bearer Token 保护聊天接口，以常量时间比较 Token，限制请求大小，并让上游服务保持在本机回环地址。日志、健康检查和诊断不会返回凭据或消息正文。

每个 Bridge 都应使用新的随机 Token。不要把 `Server/.env` 或私密 xcconfig 提交到仓库。安全报告和部署建议见 [SECURITY.md](SECURITY.md)。

## 发布

当前公开版本为 `v2.5.2`。参见 [CHANGELOG.md](CHANGELOG.md) 和 [RELEASE_NOTES_v2.5.2.md](RELEASE_NOTES_v2.5.2.md)。

## 许可证

MIT，见 [LICENSE](LICENSE)。

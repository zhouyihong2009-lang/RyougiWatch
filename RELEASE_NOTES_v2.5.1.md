# RyougiWatch v2.5.1

## 中文

### 新增功能

- 新增五种可持久化的 Watch 主题配色：绯红、翡翠、冰蓝、暮紫和琥珀。消息、按钮、页面表面和强调色会随主题同步变化。
- 重做聊天、历史和输入小屏布局，改善 Apple Watch 上的滚动、输入和操作空间。
- 支持流式回复、逐字显示、分段显示、整条显示和逐字速度调节。
- 支持照片选择、压缩、预览、发送和历史记录保留；可重试失败会保留原请求与照片。
- Bridge 在 `/health` 公布 `async_chat_jobs`、`image_attachments`、`thinking_levels`、`direct_models` 和 `image_models`。Watch 会先核对能力与当前模型。
- 当 Bridge 或当前模型不支持图片时，App 会显示明确提示，不再静默失败。
- 新增友好的模型显示名称，包括 DeepSeek Flash、DeepSeek V4 Pro，以及 Bridge 公布的直连模型。
- Bridge 支持 TokenFlux 兼容的 HTTPS Chat Completions SSE 直连，也支持配置 `DEEPSEEK_API_KEY` 后使用内置 DeepSeek 路由。
- 新增 Bridge 安全配对：App 内可填写自己的 Bridge URL 和 Token，Token 保存在 watchOS 钥匙串。
- 支持基础 Markdown 段落与行内格式、围栏代码块和部分块级 LaTeX。

- 恢复文本附件全部手表入口。输入页可请求附件，回复卡片可预览、保存和分享，附件库可新建、删除或转发给 OpenClaw。单份上限为 4 KiB UTF-8。

### 照片与模型能力

发送照片前，Watch 会读取 Bridge 公布的能力与模型列表。照片会压缩为 JPEG，并受 Bridge 的 512 KiB 请求上限约束。只有同时满足以下条件时才会提交：

- Bridge 公布 `image_attachments`。
- 当前直连模型在 `image_models` 中，或 OpenClaw Gateway 路由明确支持图片。
- Bridge 仍支持所选异步任务接口。

如果 Bridge 版本不支持照片，或所选模型没有视觉能力，界面会说明原因并保留可重试状态。显式不支持的情况不会改用另一个模型暗中发送。

`DIRECT_IMAGE_MODELS` 只应填写已经验证接受图片输入的模型，并且每个模型必须同时出现在 `DIRECT_MODELS` 中。

### 公开配置与安装

本版本是源码 Release，不包含预签名 App、IPA、Apple Team ID、证书、描述文件或任何个人安装包。安装到实体手表需要：

1. 用 Xcode 打开 `RyougiWatch.xcodeproj`。
2. 选择 `RyougiWatch2.0 Watch App` Scheme。
3. 选择自己的 Apple Development Team。
4. 将示例 Bundle Identifier 改成自己拥有的标识。
5. 构建并安装到与 Xcode 配对的手表或模拟器。

安装后，在 `历史 → 设置 → Bridge 配对` 中填写自己的 Bridge HTTPS 基础 URL 和相同于 Bridge 的 `BRIDGE_TOKEN`。URL 保存在本机偏好设置，Token 保存在钥匙串。公开默认配置没有远程 Bridge 地址或 Token。

Bridge 配置从 `Server/config.example.env` 开始：

```sh
cd Server
cp config.example.env .env
python3 -c 'import secrets; print(secrets.token_urlsafe(32))'
```

将生成值填入 `BRIDGE_TOKEN`，再运行 `./start.sh`。直连服务的完整示例见根目录 [README.zh-CN.md](README.zh-CN.md) 和 [Server/README.md](Server/README.md)。

### 富文本覆盖范围

- 支持段落级 Markdown 和常用行内 Markdown。
- 支持三反引号或三波浪线围栏代码块，并在界面中显示语言名称。
- 支持独立成块的 `$$ ... $$` 和 `\[ ... \]` LaTeX。
- 不宣称完整 LaTeX、自定义宏、行内公式、子公式排版或语法高亮。
- 复杂公式、行内数学和非常规 Markdown 会按可读文本显示，而不保证排版还原。

### 安全与兼容性

- Bridge 默认监听 `127.0.0.1`，使用 Bearer Token 和常量时间比较，并限制请求与流式响应大小。
- 不包含私有人格、关系或记忆文件、私人照片、私人截图、日志、OpenClaw 工作区、个人服务地址、签名材料或个人文件路径。
- 源码 Release 的安装路径是 Xcode 签名自建。公开源码不提供能直接安装的签名包。
- Bridge 仍需要 Python 3.9+；OpenClaw Gateway 模式还需要 Node.js 和兼容的 OpenClaw。
- 实体手表安装、通知权限、外部 HTTPS 隧道和真实视觉模型需要在用户自己的环境中验证。

### 测试与部署

watchOS 模拟器通过 32 项 XCTest，Bridge 通过 45 项本地模拟测试。42 毫米测试截图见 [中文说明](README.zh-CN.md#模拟器截图)。实体架构完成未签名构建，实体安装及真实上游服务待验证。旧 OpenClaw CLI 部署请迁移到 Gateway 或兼容 HTTP 路由。

## English

### What is new

- Added five persistent Watch themes: Crimson, Jade, Ice, Violet, and Amber. Messages, controls, and page surfaces follow the selected accent.
- Reworked the chat, history, and composer layouts for small Watch displays.
- Added streamed replies with typewriter, chunked, and complete display modes plus adjustable typing speed.
- Added photo selection, compression, preview, send, local conversation history, and retry with the original request and photo.
- The Bridge now advertises `async_chat_jobs`, `image_attachments`, `thinking_levels`, `direct_models`, and `image_models` through `/health`. The Watch validates capabilities and the selected model.
- Added explicit errors when the Bridge or selected model does not support image input.
- Added friendly labels for DeepSeek Flash, DeepSeek V4 Pro, and Bridge-advertised direct models.
- Added a TokenFlux-compatible HTTPS Chat Completions SSE relay and built-in DeepSeek routing through `DEEPSEEK_API_KEY`.
- Added secure in-app Bridge pairing. Users can set their own Bridge URL and token; the token is stored in the watchOS Keychain.
- Added basic Markdown paragraphs and inline formatting, fenced code blocks, and some block-level LaTeX.

- Request text attachments from the composer, preview and save them in chat, and create, delete, forward, or share them from the attachment library. Each UTF-8 attachment supports up to 4 KiB.

### Photo and model behavior

Before uploading, the Watch reads the Bridge capability and model lists. A photo is compressed to JPEG and checked against the Bridge's 512 KiB request limit. The request proceeds only when:

- The Bridge advertises `image_attachments`.
- The selected direct model appears in `image_models`, or the OpenClaw Gateway route explicitly supports images.
- The Bridge supports the asynchronous job API.

If the Bridge is too old or the selected model has no visual input, the UI explains the failure and keeps a retryable state. The app does not silently switch to another model.

Only add visually verified models to `DIRECT_IMAGE_MODELS`, and include each image model in `DIRECT_MODELS`.

### Public configuration and installation

This is a source release. It contains no signed app, IPA, Apple Team ID, certificate, provisioning profile, or personal installer. Physical Watch installation requires:

1. Open `RyougiWatch.xcodeproj` in Xcode.
2. Select the `RyougiWatch2.0 Watch App` scheme.
3. Select your Apple Development Team.
4. Replace the example Bundle Identifier with one you own.
5. Build and install to a paired Watch or simulator.

After installation, open `History → Settings → Bridge Pairing`, enter your Bridge HTTPS base URL, and enter the same `BRIDGE_TOKEN` used by that Bridge. The URL is stored in local preferences and the token in the Keychain. Public defaults contain no remote Bridge or token.

Start from `Server/config.example.env`:

```sh
cd Server
cp config.example.env .env
python3 -c 'import secrets; print(secrets.token_urlsafe(32))'
```

Put the generated value in `BRIDGE_TOKEN`, then run `./start.sh`. Complete direct-provider examples are in [README.md](README.md) and [Server/README.md](Server/README.md).

### Rich-text coverage

- Supports paragraph-level Markdown and common inline Markdown.
- Supports triple-backtick and triple-tilde fenced code blocks, with the language label displayed.
- Supports standalone `$$ ... $$` and `\[ ... \]` block-level LaTeX.
- Does not claim full LaTeX, custom macros, inline math, advanced formula layout, or syntax highlighting.
- Complex formulas, inline mathematics, and unusual Markdown may appear as readable plain text rather than exact typeset output.

### Security and compatibility

- The Bridge binds to `127.0.0.1` by default, uses a Bearer token with constant-time comparison, and bounds request and stream sizes.
- The public tree excludes private persona, relationship, or memory files; personal photos and screenshots; logs; OpenClaw workspaces; private service addresses; signing material; and personal filesystem paths.
- This source release installs through an Xcode-signed personal build. It does not provide a ready-to-install signed binary.
- The Bridge requires Python 3.9+. OpenClaw Gateway mode also requires Node.js and a compatible OpenClaw installation.
- Physical Watch installation, notification permission, external HTTPS exposure, and a real vision model must be validated in each deployment environment.

### Verification and deployment

The watchOS simulator passed 32 XCTest cases, and the Bridge passed 45 tests with local simulated upstreams. The [English README](README.md#simulator-screenshots) includes verified 42 mm simulator captures. The unsigned device build passed. Physical installation and live provider tests remain unverified. Migrate legacy OpenClaw CLI deployments to the Gateway or compatible HTTP transport.

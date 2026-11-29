# RyougiWatch / Watch AI

[English](README.md) | **简体中文**

RyougiWatch 是一款可自定义的 Apple Watch AI 助手客户端。全新安装默认使用中性的产品名称 **Watch AI** 和助手名称 **AI Assistant**。原版两仪式风格作为可选示例主题保留。

## 功能

- SwiftUI 原生 watchOS 客户端；支持自定义主题、名称、颜色及 SF Symbols 头像。
- 无需修改源代码即可配置 Bridge 地址；使用 Apple Keychain 保存 Bridge Token。
- 经身份验证的 Bridge 可连接 OpenClaw CLI 或兼容的 HTTP AI 后端。
- 本地对话历史、重试处理和脱敏诊断信息。

## 架构

```text
Apple Watch App
       ↓ HTTPS + Bearer Token
Bridge API
       ↓ 私有/本地连接
AI 后端或网关
```

Watch 只连接用户指定的 Bridge 地址，无需直接将网关暴露在公网。Bridge 可使用 Mock 模式、本地 OpenClaw CLI 或兼容的 HTTP 后端。本仓库包含 watchOS 客户端和 Python Bridge，不包含 AI 模型、OpenClaw、托管基础设施、DNS、TLS 终止服务或隧道服务。

## 环境要求

- **RyougiWatch**：工程记录的最低 watchOS 版本为 9.0。
- **RyougiWatch2.0 Watch App**：工程记录的最低 watchOS 版本为 26.2。
- **RyougiWatch2.0**：较新 Watch App 的容器 target。

工程元数据记录 Xcode 工具版本 26.0/26.3、Swift 5 语言模式。请使用提供目标所需 SDK 的 macOS/Xcode 环境。Python Bridge 需要 Python 3.9 或更高版本，无第三方 Python 依赖。

## 安装

1. 克隆仓库，在 Xcode 中打开 `RyougiWatch.xcodeproj`。
2. 为各 target 配置自己的 Apple Development Team，并将通用的 `org.example.*` Bundle Identifier 替换为自己拥有的标识符。
3. 构建并启动合适的 Watch target。
4. 滑动到历史记录页，打开 **Bridge 设置**，输入 Bridge 基础 URL 和 Token。

URL 保存在本地偏好设置中，Token 保存在 Keychain 中。配置缺失时请求会在本地报错，应用不存在隐藏的备用服务。

### 可选：开发者 URL 默认值

```sh
cp RyougiWatch/Config.local.xcconfig.example RyougiWatch/Config.local.xcconfig
```

只在本地文件中编辑 URL 默认值；该文件已被 Git 忽略。不要将 Token 放入 xcconfig 或 plist，因为构建设置可能出现在产物和日志中。

## Bridge 配置

```sh
cd Server
cp config.example.env .env
python3 -c 'import secrets; print(secrets.token_urlsafe(32))'
```

将生成的值填入 `BRIDGE_TOKEN`。独立测试时保持 `MOCK_MODE=true`，然后运行 `./start.sh`。本地 OpenClaw 使用 `OPENCLAW_MODE=cli`；兼容的私有 HTTP 后端使用 `OPENCLAW_MODE=http`。协议和部署设置详见 [Server/README.md](Server/README.md)。

## 个性化设置

在 Watch App 中打开 **历史记录 → 外观与名称**，可更改 App 名称、助手名称、主题预设、强调色、背景色、聊天气泡颜色以及 SF Symbol 头像。默认预设位于 `RyougiWatch/Theme/DefaultTheme.swift`；`Config.example.json` 描述中性配置结构，不包含服务凭据。

`RyougiWatch/Theme/RyougiTheme.swift` 将暗红风格和“两仪式”名称保留为**可选示例主题**，新用户默认不会启用；其中不含角色图像或第三方版权插画。

## Bridge API

Watch 向 `POST /chat` 发送含 `message`、`session_id` 和 `request_id` 的 JSON，以及以下请求头：

```http
Authorization: Bearer <BRIDGE_TOKEN>
Content-Type: application/json
```

成功响应示例：`{"success": true, "reply": "Example response"}`。`GET /health` 返回 Bridge 进程状态，不包含凭据或上游详情。

## 安全

不要将真实 API Key、Token、私有服务地址、个人数据、Apple 证书或签名文件提交到公开仓库。Bridge 日志设计为不记录授权头、Token、消息、会话 ID、客户端地址、上游 URL 或原始子进程错误。网络示例使用环回地址或保留的 `.invalid` 顶级域名。

发布前运行：

```sh
python3 scripts/audit_release.py .
python3 -m unittest -v scripts/test_release_structure.py
```

如需对私有的确切值进行比较，可使用 `--known-values-file` 指定存放在仓库之外、未被跟踪的值文件。扫描器输出类别和位置，不输出匹配文本。

## 测试

Bridge 测试使用临时环回服务器，并模拟所有 CLI/HTTP 上游调用：

```sh
cd Server
python3 -m unittest -v test_server.py
```

Apple 构建验证状态见 [PUBLIC_BUILD_TEST_REPORT.md](PUBLIC_BUILD_TEST_REPORT.md)，脱敏检查结果见 [FINAL_SECRET_SCAN_REPORT.md](FINAL_SECRET_SCAN_REPORT.md)。

## 资源与版权

随附图标为新生成的中性占位素材；不包含原角色图片、动画截图、私人截图、自定义字体或第三方二进制框架。Apple SF Symbols 通过系统名称引用，不作为文件再分发。详见 [ASSET-NOTICE.md](ASSET-NOTICE.md)。

## 许可证

本项目采用 [MIT License](LICENSE)。

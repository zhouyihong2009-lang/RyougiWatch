[English](README.md) · **简体中文**

# RyougiWatch

**把你自托管的 AI 助手带到 Apple Watch 上。** 抬腕发问，使用 OpenClaw Gateway 模式时，可以边生成边看回复。

[本机试跑 Bridge](#试跑-bridge) · [构建手表应用](#构建手表应用) · [下载源码](https://github.com/zhouyihong2009-lang/RyougiWatch/releases)

## 项目亮点

- **实时阅读回复。** OpenClaw Gateway 模式通过 Bridge 流式传输正文。连接中断后，手表会通过轮询继续读取同一个任务。
- **按自己的节奏阅读。** 在「历史 → 设置」选择逐字、分段或整条显示，也可以调整逐字速度、聊天字号和设备上的回复完成提醒。
- **接入自己的 AI 后端。** Python Bridge 支持 OpenClaw Gateway、OpenClaw CLI 和兼容的 HTTP 后端。Mock 模式可独立运行。

```text
Apple Watch ── HTTPS ──> Python Bridge ──> 你的 AI 后端
```

## 试跑 Bridge

在装有 Python 3.9 或更高版本的电脑上，按 [本机 Mock 快速试用](Server/README.md#local-mock-quickstart) 启动 Bridge，并发送一条带认证的聊天请求。整个流程只在本机运行，无需 Apple Watch、Xcode、Node.js 或 OpenClaw。

## 构建手表应用

1. 在 Mac 上用 Xcode 打开 `RyougiWatch.xcodeproj`，选择 `RyougiWatch2.0 Watch App` scheme，并使用 watchOS 26.2 或更新的 SDK。旧的 `RyougiWatch` target 声明的最低版本是 watchOS 9.0。验证记录覆盖 26.2 的 scheme。
2. 如需安装到真机，选择自己的 Apple Development Team，并把示例 Bundle Identifier 改成你拥有的标识。
3. 部署一个手表或模拟器能访问的 Bridge。在服务器上让 Bridge 和 Gateway 监听回环地址，通过 HTTPS 入口访问 Bridge。首次连通测试可以继续用 Mock 模式。
4. 把 `RyougiWatch/Config.example.xcconfig` 复制为 `RyougiWatch/Config.local.xcconfig`。在副本里设置 `APP_ENVIRONMENT = production`，把 `BRIDGE_PRODUCTION_BASE_URL` 的主机名换成自己的，并把 `BRIDGE_TOKEN` 设成与 Bridge 相同的值。保留 xcconfig 里的 `https:/$()/` 写法。Debug 构建的启动自检也会检查有效的 Production HTTPS 地址和 Token。
5. 构建并运行手表应用。在「历史 → 设置 → 启动自检」检查连接，然后发送一条消息。

Git 会忽略本地 xcconfig。当前版本会把 Token 嵌入构建产物，请仅在自己的设备使用该构建。分发前请阅读[凭据与分发说明](SECURITY.md#distribution-boundary)。

## 接入 OpenClaw

选择 `openclaw-gateway` 模式即可接收 OpenClaw 流式回复。该模式需要 Node.js 和提供兼容 Gateway 运行时的 OpenClaw 安装。支持思考强度的后端可通过 Bridge 告知手表有哪些档位可选。配置和其他模式见 [Bridge 指南](Server/README.md#choose-a-backend)。

## 版本与验证

工程版本为 **2.5.0**。发布包提供可用 Xcode 构建的源码。原 v2.5.0 的验证记录包含 watchOS 26.2 模拟器测试和未签名的设备目标构建。签名真机安装仍待验证。详见[发布说明](RELEASE_NOTES_v2.5.0.md)和[验证记录](VERIFICATION.md)。

试用后，欢迎在 [GitHub Issues](https://github.com/zhouyihong2009-lang/RyougiWatch/issues) 分享你的 watchOS 版本、后端模式和使用反馈。涉及敏感信息的问题请按[安全报告流程](SECURITY.md#reporting)提交。

[MIT 许可证](LICENSE) · [资源说明](ASSET-NOTICE.md)

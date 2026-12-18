# RyougiWatch v2.5.2

## 中文

- 块级 LaTeX 公式支持完整的上下分式、嵌套分式和上下标。较短公式直接显示，长公式可横向滚动。
- RyougiCodex 可连接独立的 OpenClaw Agent，查看已安装的技能和插件，以及本轮的工具活动和上游思考摘要。
- 外接模型支持自定义人格，并可在手表上选择模型公布的思考强度。切换模型后，可用「重新回复」再回答同一条提问。
- 支持预览 Agent 回传的照片、用内置阅读器打开 Markdown 或纯文本，以及使用自建 Bridge 联网搜索。

使用 Xcode 构建源码，在「设置 → Bridge 配对」中填写自己的 Bridge 地址和令牌。模型凭据由部署者自行配置。部署说明见 README 和 Server/README.md。下载资产提供源码 ZIP 和 SHA-256 校验文件。旧版独立 Scheme 的最低部署目标是 watchOS 10.0。

## English

- Display math now renders stacked and nested fractions and superscripts or subscripts. Long equations can scroll horizontally on the Watch.
- RyougiCodex connects to a dedicated OpenClaw action agent, lists installed skills and plugins, and displays tool activity and upstream reasoning summaries.
- Set a persona for direct models, choose model-specific reasoning levels, and use **Reply again** to regenerate an answer with the selected model.
- Preview images returned by the agent, open Markdown and plain-text files in the built-in reader, and use optional web search on a self-hosted Bridge.

Build the source with Xcode, then pair the Watch with your own Bridge and configure any provider credentials in your deployment. The assets include the source ZIP and its SHA-256 checksum. See README and Server/README.md for setup. The older standalone scheme targets watchOS 10.0 or later.

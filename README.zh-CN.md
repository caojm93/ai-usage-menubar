<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/app-icon-dark.png">
    <img src="docs/images/app-icon-light.png" width="112" alt="AI Usage 应用图标：三条用量进度条">
  </picture>
</p>

<h1 align="center">AI Usage</h1>

<p align="center">
  <b>所有 AI 编程工具额度，尽在 Mac 菜单栏。</b><br>
  一眼查看 Claude Code、Codex、Cursor、Antigravity、GitHub Copilot、<br>
  Devin、Grok、Kiro、Z.ai、Command Code 和 Token Harbor 的剩余额度与重置时间。
</p>

<p align="center">
  <a href="README.md">English</a> · <b>简体中文</b>
</p>

<p align="center">
  <a href="https://github.com/burakgon/ai-usage-menubar/releases/latest"><img src="https://img.shields.io/github/v/release/burakgon/ai-usage-menubar?label=upstream%20release&color=0B7F86" alt="Latest upstream release"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-0B7F86?logo=apple&logoColor=white" alt="需要 macOS 26 或更高版本">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/caojm93/ai-usage-menubar?color=0B7F86" alt="MIT License"></a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-dark.webp">
    <img src="docs/images/hero-light.webp" width="880" alt="AI Usage 菜单栏面板界面预览">
  </picture>
</p>

AI 编程代理在额度耗尽时会中途停止任务。**AI Usage** 让所有关键数据触手可及：每个会话（Session）和每周（Weekly）额度的余量、精确重置倒计时，以及你账户中已累积的额度重置次数（Banked Resets）。它直接复用你本机工具已有的登录状态，无需任何额外配置。

- **零配置即用**：无需注册账号、无需填写 API Key 或密码。只要你已在对应工具中登录，AI Usage 就能自动读取额度。
- **隐私安全**：仅直连各厂商自身的用量接口，无任何中转服务器、无统计分析、无遥测，也不持久化保存历史用量。
- **极致轻量**：两次刷新之间 CPU 占用实测为 `0.0%`，面板关闭即释放视图资源。
- **原生体验**：基于 SwiftUI 与 macOS Liquid Glass 构建，适配浅色与深色外观，支持中英双语自适应及实时切换。

## 多语言支持（简体中文 / English）

本仓库在完整保留上游英文界面与兼容性的基础上，内置了 macOS 原生多语言本地化（`Localizable.xcstrings` + 应用内实时语言切换）：

- **默认跟随系统**：当 macOS 系统首选语言为简体中文时，启动即自动显示简体中文界面、中文状态提示与中文菜单栏悬浮提示。
- **面板内实时切换**：打开菜单栏面板进入 **设置（Settings）**，点击右上角的 `🌐` 语言菜单即可在 **跟随系统**、**简体中文** 与 **English** 之间即时切换，无需重启应用。

## 支持的工具

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/providers-dark.webp">
    <img src="docs/images/providers-light.webp" width="880" alt="支持工具的用量卡片预览">
  </picture>
</p>

| 工具 | 可查看的数据 | 登录凭据来源 |
| --- | --- | --- |
| **Claude Code** | 会话、每周、Sonnet 与 Fable 额度，账单币种额外用量，已累积重置次数 | Claude Code 已保存的登录凭据 |
| **Codex** | 会话、每周与 Spark 额度，积分（Credits），已累积重置次数 | Codex 的 ChatGPT 登录凭据 |
| **Cursor** | 总用量、自动模式与 API 用量，按需消费金额 | Cursor CLI 登录（`agent login`），或 Cursor 3.27 之前的编辑器登录 |
| **Antigravity** | Gemini 会话与每周额度、Argon 每周额度、Claude 池额度 | Antigravity 的 Google 登录凭据，或正在运行的桌面应用 / `agy` CLI |
| **Gemini** | 独立的 Gemini 5 小时会话与每周算力额度、套餐等级与重置时间（与 Antigravity 独立） | Gemini Mac 客户端 / 本地浏览器已登录会话（支持一键导入或粘贴 Cookie） |
| **GitHub Copilot** | 积分、对话与代码补全额度 | Copilot 编辑器登录或 GitHub CLI（`gh`） |
| **Devin** | 每日与每周配额 | Devin 登录凭据 |
| **Grok** | 每周配额 | Grok CLI 登录凭据 |
| **Kiro** | 积分、免费试用积分与超额消费 | Kiro 或 `kiro-cli` 登录凭据，或 `KIRO_API_KEY` |
| **Z.ai** | GLM Coding Plan 会话、每周与联网搜索额度 | Claude Code 或 OpenCode 中配置的密钥，或 `ZAI_API_KEY` |
| **Command Code** | 5 小时会话与每周额度 | Command Code 登录（`cmd login`），或 `COMMAND_CODE_API_KEY` |
| **Token Harbor** | Pass 套餐或免费模型的每周额度 | `tokenharbor connect`、指向 Token Harbor 的 Claude Code 配置，或 `TOKENHARBOR_API_KEY` |

只有你 Mac 上实际安装了的工具才会显示卡片；已安装但未登录的工具会保留显示，并给出明确的登录指引。

## 自定义菜单栏显示

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/menubar-dark.webp">
    <img src="docs/images/menubar-light.webp" width="880" alt="四种菜单栏展示样式预览">
  </picture>
</p>

你可以自由选择任意工具及其任意额度指标显示在菜单栏上：只选单项时仅展示数字，多项并列时自动附带紧凑微标，而 `↻3` 代表你有 3 次可用的累积重置。面板顶部可随时在「剩余」与「已用」模式之间一键切换。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/settings-dark.webp">
    <img src="docs/images/settings-light.webp" width="880" alt="AI Usage 设置面板预览">
  </picture>
</p>

支持拖拽调整工具卡片顺序，支持设置每 1、5、15、30 或 60 分钟自动刷新，也可随时手动点击刷新按钮。

<details>
<summary><b>菜单栏显示规则说明</b></summary>

- 初次使用时，默认勾选 Claude Code 和 Codex 的**每周**额度，数值模式默认为**剩余**。
- 当某个已勾选指标在当前账户上不存在时（例如部分没有 5 小时窗口的 Claude 账户），会自动回退显示该工具的默认指标，而不会改写你的保存配置。
- 面板会列出每次累积重置的过期时间，并在最近一次即将于 24 小时内过期时以橙色高亮提醒。
- 当某个会话窗口按当前消耗速度预计会在重置前提前耗尽时，卡片会显示预计耗尽时间，并在面板与菜单栏上显示沙漏图标 `⌛`。速度基于本次会话开始至今的平均消耗实时推算，不跨刷新存储历史记录。每周与每月窗口不作耗尽预测。
- 百分比数值严格按各厂商接口原始返回值展示；仅进度条长度限制在 `0...100` 范围内，且剩余百分比不会低于 `0%`。

</details>

## 隐私说明

- AI Usage 仅读取本机开发工具已保存的凭据，绝不要求输入密钥、密码或账号。
- 网络请求仅发往各厂商自己的官方用量端点，不存在任何 AI Usage 自建服务器、统计分析或遥测。
- 凭据与令牌绝不会被打印、写入日志或发送到任何第三方地址。
- 完全只读：仅展示累积重置次数而绝不自动兑换，不会对你的账户状态做任何修改。
- 用量数据仅保存在内存中，退出即清空；刷新暂时失败时会保留上一次成功读取的数据并标记为未更新。

各工具的详细接口契约说明请参阅 [docs/provider-contracts.md](docs/provider-contracts.md)。

## 从源码构建与安装（含中文支持）

需要 **macOS 26 或更高版本** 以及 **Xcode 27 或更高版本**。

```bash
git clone https://github.com/caojm93/ai-usage-menubar.git
cd ai-usage-menubar
./scripts/install.sh
```

该脚本会自动编译 Release 版本、关闭旧进程、清理临时构建产物，安装到 `/Applications/AI Usage.app` 并立即启动（AI Usage 常驻于菜单栏，不占用程序坞图标）。如需开发调试，可直接打开 `AIUsage.xcodeproj` 并运行 `AIUsage` Scheme。

> 如需下载上游英文原版签名安装包，也可前往上游 Releases 下载 [AI-Usage.dmg](https://github.com/burakgon/ai-usage-menubar/releases/latest/download/AI-Usage.dmg)。

运行单元测试：

```bash
xcodebuild test \
  -project AIUsage.xcodeproj \
  -scheme AIUsage \
  -destination 'platform=macOS'
```

应用采用 SwiftUI + AppKit 编写，外部依赖仅有用于签名自动更新的 [Sparkle](https://github.com/sparkle-project/Sparkle)。

## 常见问题（FAQ）

<details>
<summary><b>支持哪些订阅套餐？</b></summary>

支持所有套餐。AI Usage 会原样展示各厂商为当前账户返回的额度窗口，并在接口提供套餐名称时一并显示。

</details>

<details>
<summary><b>Codex 不显示用量怎么办？</b></summary>

请使用 ChatGPT 账号登录 Codex。仅使用 API Key 认证时无法读取 ChatGPT 订阅额度。

</details>

<details>
<summary><b>为什么不使用 <code>CLAUDE_CODE_OAUTH_TOKEN</code>？</b></summary>

Setup Token 不包含 Claude 用量接口所需的 `profile` 权限范围。正常登录 Claude Code 后，AI Usage 即可自动读取该登录凭据。

</details>

<details>
<summary><b>提示 Cursor 编辑器登录凭据已加密怎么办？</b></summary>

Cursor 3.27 及更高版本使用仅 Cursor 自身可读的密钥加密了编辑器登录状态，而 AI Usage 不会读取其他应用的私有加密存储。请安装 [Cursor CLI](https://cursor.com/docs/cli/installation) 并运行一次 `agent login`，AI Usage 会改为读取 CLI 登录状态。

</details>

<details>
<summary><b>Antigravity 显示无法读取配额怎么办？</b></summary>

Google 的云端接口不对部分账号（如 Starter 账号）开放配额查询。此时只需打开 Antigravity 桌面端或运行 `agy`，AI Usage 会自动从本地运行的进程读取配额。

</details>

<details>
<summary><b>可以在 AI Usage 里直接兑换额度重置吗？</b></summary>

不可以。重置次数仅作只读展示，请在对应工具的官方应用中兑换。

</details>

## 致谢与版权说明

本仓库基于 [burakgon/ai-usage-menubar](https://github.com/burakgon/ai-usage-menubar) Fork 并添加了简体中文本地化支持。

上游项目的 Provider 接口契约与部分系统边界实现改编自 [OpenUsage](https://github.com/robinebers/openusage)，单色 Claude 与 Codex 图标路径改编自 [CodexBar](https://github.com/steipete/CodexBar)。完整第三方归属声明请参阅 [NOTICE](NOTICE)。各服务名称与商标均归各自所有者所有，仅用于标识对应服务，不代表官方背书。

## 许可证

AI Usage 基于 [MIT License](LICENSE) 开源发布。

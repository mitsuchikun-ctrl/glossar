<p align="center"><img src="docs/icon.png" width="128" alt="Glossar 图标"></p>

<h1 align="center">Glossar</h1>
<p align="center">一款安静的 Mac 阅读器，配有 AI 阅读伙伴。</p>
<p align="center"><a href="README.md">English</a> · <b>简体中文</b> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.es.md">Español</a> · <a href="README.fr.md">Français</a></p>

<p align="center"><a href="https://github.com/mitsuchikun-ctrl/glossar/releases/latest"><b>⬇ 下载最新版本</b></a><br><sub>Apple 芯片 · macOS 27 或更高版本</sub></p>

<p align="center"><img src="docs/screenshot.png" width="800" alt="Glossar 的 AI 侧边栏中引用了一句原文"></p>

Glossar 是一款安静、沉浸的阅读器：没有杂乱，没有干扰，只有你和页面。

它打开文档的方式和“预览”一样：轻巧、快速、不打扰。需要帮助时，选中任意一段文字，它就会被引用到侧边栏，随时可以提问、翻译或解释。AI 会结合整份文档来回答，就像一位老师或专家在身边陪你一起读。

**Glossar 帮你思考，而不是替你思考。** 它是帮助你理解所读内容的工具，AI 只是身边的助手。你专注于页面，自己思考；AI 在你开口时解释、翻译和回答，而不是直接把结论交给你。

## 功能

- **选中 → 引用 → 提问。** 选中文字，它就出现在侧边栏。可以直接提问，也可以点按“翻译”或“解释”。追问会保留上下文。
- **框选提问。** 在图表、表格或图片上框出一个区域，然后针对它提问。
- **双语阅读。** 原文下方逐段显示译文，一键切换译文语言。
- **阅读伙伴角色。** 伙伴、老师、专家，或你自定义的角色，还可以一键生成整份文档的摘要。
- **笔记。** 把有用的回答保存到每份文档专属的 Markdown 笔记文件中，并附带回到原页面的链接。
- **分享。** 通过“分享”按钮导出笔记：存为 Markdown、存入 Obsidian 资料库，或复制后粘贴到飞书、Word 等其他应用。
- **不止 PDF。** 支持 PDF、Word（.docx）、EPUB 和网页（在 Safari 中选择“分享 → Glossar”）。
- **引导式设置。** 一位友好的向导会悬浮在“设置”之上，逐步指出每一次点击来设置你的 AI；另有一段简短的导览，演示如何选中、引用和提问。两者都可以随时重新开始。
- **用你的语言回答。** 回答默认跟随 Mac 的语言，也可以在“设置”中选择中文或 English。
- **页面缩略图、标签页、搜索**，以及英文和简体中文界面。

## AI 模型

在“设置 → 模型”中选择一种（或点击 **重新开始 AI 设置指南**，跟着向导操作）：

- **API：** Claude 或任何兼容 OpenAI 的服务，使用你自己的 API 密钥。
- **AI 助手：** 使用你 Mac 上已有的 AI 应用（例如 Claude Code、Codex 或 Gemini）。Glossar 会列出它找到的应用；如果是其他应用，输入应用名称并点击 **设置**。
- **本地模型：** 你自己 Mac 或本地网络上的 LM Studio 或 Ollama。数据不会离开你的网络。Glossar 会告诉你，你的 Mac 是否足够胜任。

## 隐私

- API 密钥保存在 macOS 钥匙串中。
- Glossar 只会连接你选择的模型服务；仅当你点击 **检查更新** 时才会连接 GitHub。没有账号，没有分析统计，也没有跟踪。
- 笔记是普通的 Markdown 文件，位于 `~/Documents/Glossar Notes`。

## 安装

**系统要求：** 搭载 Apple 芯片（M1 或更新）的 Mac，以及 macOS 27 或更高版本。

1. 从 [Releases](https://github.com/mitsuchikun-ctrl/glossar/releases/latest) 页面下载最新的 `Glossar-<version>.dmg`。
2. 打开它，把 **Glossar** 拖到 **应用程序** 上。
3. 第一次打开时，macOS 会提示无法验证开发者，因为此版本未经 Apple 公证。请打开 **系统设置 → 隐私与安全性**，向下滚动并点击 **仍要打开**。只需操作这一次。

如果你更习惯用终端：

```sh
xattr -dr com.apple.quarantine /Applications/Glossar.app
```

## 从源码构建

你需要一台运行 macOS 27 的 Apple 芯片 Mac，并在 /Applications 中安装 Xcode 27。

```sh
./build.sh release   # builds build/Glossar.app
./build.sh test      # runs the test suite
```

应用采用临时（ad hoc）签名，仅供你自己的 Mac 使用。将 `AIR_SIGN_IDENTITY` 设为你的 Developer ID，即可用你自己的证书签名。

项目是一个包含两个 target 的 Swift package：`ReaderCore`（文档、AI 服务、笔记；不含界面）和 `AIReader`（SwiftUI 应用）。“分享 → Glossar”扩展位于 `Extensions/GlossarShare`。

## 许可证

Copyright © 2026 the Glossar authors.

Glossar 是自由软件：你可以依据自由软件基金会发布的 GNU 通用公共许可证第 3 版，或（由你选择）任何更新版本的条款，重新分发和／或修改它。我们希望它有用，但不提供任何担保。完整条文见 [LICENSE](LICENSE)。

## 状态

最新版本：0.4.1。欢迎在 [Issues](../../issues) 中提出反馈和报告问题。

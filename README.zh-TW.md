<p align="center"><img src="docs/icon.png" width="128" alt="Glossar 圖示"></p>

<h1 align="center">Glossar</h1>
<p align="center">一款安靜的 Mac 閱讀器，附有 AI 閱讀夥伴。</p>
<p align="center"><a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <b>繁體中文</b> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.es.md">Español</a> · <a href="README.fr.md">Français</a></p>

<p align="center"><a href="https://github.com/mitsuchikun-ctrl/glossar/releases/latest"><b>⬇ 下載最新版本</b></a><br><sub>Apple 晶片 · macOS 27 或以上版本</sub></p>

<p align="center"><img src="docs/screenshot.png" width="800" alt="Glossar 的 AI 側邊欄中引用了一句原文"></p>

Glossar 是一款安靜、沉浸的閱讀器：沒有雜亂，沒有干擾，只有你和頁面。

它開啟文件的方式和「預覽程式」一樣：輕巧、快速、不打擾。需要協助時，選取任一段文字，它就會被引用到側邊欄，隨時可以提問、翻譯或解釋。AI 會參考整份文件來回答，就像一位老師或專家在旁陪你一起讀。

**Glossar 幫你思考，而不是替你思考。** 它是協助你理解所讀內容的工具，AI 只是身邊的助手。你專注於頁面，自己思考；AI 在你開口時解釋、翻譯與回答，而不是直接把結論交給你。

## 功能

- **選取 → 引用 → 提問。** 選取文字，它就會出現在側邊欄。可以直接提問，也可以按一下「翻譯」或「解釋」。後續追問會保留上下文。
- **框選提問。** 在圖表、表格或圖片上框出一個範圍，然後針對它提問。
- **雙語閱讀。** 原文下方逐段顯示譯文，一鍵切換譯文語言。
- **閱讀夥伴角色。** 夥伴、老師、專家，或你自訂的角色，還能一鍵產生整份文件的摘要。
- **筆記。** 把有用的回答儲存到每份文件專屬的 Markdown 筆記檔案中，並附上回到原頁面的連結。
- **分享。** 透過「分享」按鈕匯出筆記：存成 Markdown、存入 Obsidian 資料庫，或複製後貼到飛書、Word 等其他軟體。
- **不只 PDF。** 支援 PDF、Word（.docx）、EPUB 和網頁（在 Safari 中選擇「分享 → Glossar」）。
- **引導式設定。** 一位親切的導覽員會浮在「設定」視窗上方，逐步指出每一次點按來設定你的 AI；另有一段簡短的導覽，示範如何選取、引用與提問。兩者都可以隨時重新開始。
- **用你的語言回答。** 回答預設跟隨 Mac 的語言，也可以在「設定」中選擇中文或 English。
- **頁面縮圖、標籤頁、搜尋**，以及英文與簡體中文介面。

## AI 模型

在「設定 → 模型」中選擇一種（或點按 **重新開始 AI 設定指南**，跟著導覽員操作）：

- **API：** Claude 或任何相容 OpenAI 的服務，使用你自己的 API 金鑰。
- **AI 助手：** 使用你 Mac 上已有的 AI 軟體（例如 Claude Code、Codex 或 Gemini）。Glossar 會列出它找到的軟體；若是其他軟體，輸入名稱並點按 **設定**。
- **本機模型：** 你自己 Mac 或區域網路上的 LM Studio 或 Ollama。資料不會離開你的網路。Glossar 會告訴你，你的 Mac 是否足以勝任。

## 隱私

- API 金鑰儲存在 macOS 鑰匙圈中。
- Glossar 只會連線到你所選擇的模型服務；只有在你點按 **檢查更新** 時才會連線到 GitHub。沒有帳號，沒有分析統計，也沒有追蹤。
- 筆記是純 Markdown 檔案，位於 `~/Documents/Glossar Notes`。

## 安裝

**系統需求：** 搭載 Apple 晶片（M1 或更新）的 Mac，以及 macOS 27 或以上版本。

1. 從 [Releases](https://github.com/mitsuchikun-ctrl/glossar/releases/latest) 頁面下載最新的 `Glossar-<version>.dmg`。
2. 開啟它，將 **Glossar** 拖移到 **應用程式** 上。
3. 第一次開啟時，macOS 會提示無法驗證開發者，因為此版本未經 Apple 公證。請打開 **系統設定 → 隱私權與安全性**，向下捲動並點按 **強制打開**。只需要操作這一次。

如果你偏好使用終端機：

```sh
xattr -dr com.apple.quarantine /Applications/Glossar.app
```

## 從原始碼建置

你需要一台執行 macOS 27 的 Apple 晶片 Mac，並在 /Applications 中安裝 Xcode 27。

```sh
./build.sh release   # builds build/Glossar.app
./build.sh test      # runs the test suite
```

App 採用臨時（ad hoc）簽署，僅供你自己的 Mac 使用。將 `AIR_SIGN_IDENTITY` 設為你的 Developer ID，即可用你自己的憑證簽署。

專案是一個包含兩個 target 的 Swift package：`ReaderCore`（文件、AI 服務、筆記；不含介面）和 `AIReader`（SwiftUI App）。「分享 → Glossar」擴充功能位於 `Extensions/GlossarShare`。

## 授權條款

Copyright © 2026 the Glossar authors.

Glossar 是自由軟體：你可以依據自由軟體基金會發布的 GNU 通用公共授權條款第 3 版，或（由你選擇）任何更新版本的條款，重新散布及／或修改它。我們希望它有用，但不提供任何擔保。完整條文請見 [LICENSE](LICENSE)。

## 狀態

最新版本：0.4.1。歡迎在 [Issues](../../issues) 提出回饋與回報問題。

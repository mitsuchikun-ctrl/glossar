<p align="center"><img src="docs/icon.png" width="128" alt="Glossar icon"></p>

<h1 align="center">Glossar</h1>
<p align="center">A quiet Mac reader with an AI reading partner.</p>
<p align="center"><b>English</b> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.es.md">Español</a> · <a href="README.fr.md">Français</a></p>

<p align="center"><a href="https://github.com/mitsuchikun-ctrl/glossar/releases/latest"><b>⬇ Download the latest version</b></a><br><sub>Apple silicon · macOS 27 or later</sub></p>

<p align="center"><img src="docs/screenshot.png" width="800" alt="Glossar with a sentence quoted in the AI sidebar"></p>

Glossar is a quiet, immersive reader: no clutter and no distractions, just you and the page.

It opens documents the way Preview does: light, fast and out of the way. When you want help, select any passage and it is quoted in the sidebar, ready for you to ask, translate or explain. The AI answers with the whole document in mind, like a teacher or an expert reading alongside you.

**Glossar helps you think, not think for you.** It is a tool for understanding what you read, with AI as a helper at your side. You stay focused on the page and do the thinking yourself; the AI explains, translates and answers when you ask, instead of handing you conclusions.

## Features

- **Select → quote → ask.** Select text and it appears in the sidebar. Ask a question, or tap Translate or Explain. Follow-up questions keep the context.
- **Box and ask.** Draw a box around a chart, table or picture and ask about it.
- **Bilingual reading.** Read the original with a translation under each paragraph, and switch the translation language in one click.
- **Reading partner roles.** Partner, Teacher, Expert or your own role, and a one-click summary of the whole document.
- **Notes.** Save useful answers to a Markdown notes file for each document, with links back to the page.
- **Share.** Export notes through the Share button: save as Markdown, save to an Obsidian vault, or copy for Feishu, Word or other apps.
- **More than PDF.** Opens PDF, Word (.docx), EPUB and web pages (Share → Glossar from Safari).
- **Guided setup.** A friendly guide floats over Settings and points at each click to set up your AI, and a short tour shows how to select, quote and ask. Restart either one any time.
- **Answers in your language.** Answers follow your Mac's language, or choose 中文 or English in Settings.
- **Page thumbnails, tabs, search,** and English and Simplified Chinese interfaces.

## AI models

Choose one in Settings → Model (or click **Restart AI Setup Guide** and follow the guide):

- **API:** Claude or any OpenAI-compatible service, with your own API key.
- **AI Bot:** use an AI app you already have on your Mac (for example Claude Code, Codex or Gemini). Glossar lists the ones it finds; for any other app, type its name and click **Set Up**.
- **Local model:** LM Studio or Ollama on your own Mac or local network. Nothing leaves your network. Glossar tells you whether your Mac is strong enough.

## Privacy

- API keys are stored in the macOS Keychain.
- Glossar only connects to the model service you choose, and to GitHub only when you click **Check for Updates**. There are no accounts, analytics or tracking.
- Notes are plain Markdown files in `~/Documents/Glossar Notes`.

## Install

**Requirements:** a Mac with Apple silicon (M1 or later) and macOS 27 or later.

1. Download the latest `Glossar-<version>.dmg` from the [Releases](https://github.com/mitsuchikun-ctrl/glossar/releases/latest) page.
2. Open it and drag **Glossar** onto **Applications**.
3. The first time you open it, macOS warns that it can't verify the developer, because this build is not notarised by Apple. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. You only need to do this once.

If you prefer Terminal:

```sh
xattr -dr com.apple.quarantine /Applications/Glossar.app
```

## Build from source

You need Xcode 27, installed in /Applications, on an Apple silicon Mac with macOS 27.

```sh
./build.sh release   # builds build/Glossar.app
./build.sh test      # runs the test suite
```

The app is signed ad hoc for your own Mac. Set `AIR_SIGN_IDENTITY` to your Developer ID to sign it with your own certificate.

The project is a Swift package with two targets: `ReaderCore` (documents, AI providers, notes; no UI) and `AIReader` (the SwiftUI app). The Share → Glossar extension lives in `Extensions/GlossarShare`.

## License

Copyright © 2026 the Glossar authors.

Glossar is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, version 3 of the License, or (at your option) any later version. It is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY. See [LICENSE](LICENSE) for the full text.

## Status

Latest version: 0.4.1. Feedback and bug reports are welcome in [Issues](../../issues).

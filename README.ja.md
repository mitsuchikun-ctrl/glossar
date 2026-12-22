<p align="center"><img src="docs/icon.png" width="128" alt="Glossar のアイコン"></p>

<h1 align="center">Glossar</h1>
<p align="center">AI の読書パートナーと一緒に読む、静かな Mac 用リーダー。</p>
<p align="center"><a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <b>日本語</b> · <a href="README.ko.md">한국어</a> · <a href="README.es.md">Español</a> · <a href="README.fr.md">Français</a></p>

<p align="center"><a href="https://github.com/mitsuchikun-ctrl/glossar/releases/latest"><b>⬇ 最新版をダウンロード</b></a><br><sub>Apple シリコン · macOS 27 以降</sub></p>

<p align="center"><img src="docs/screenshot.png" width="800" alt="AI サイドバーに一文が引用された Glossar"></p>

Glossar は、静かに没頭できるリーダーです。余計なものも、気を散らすものもなく、あるのはあなたとページだけです。

「プレビュー」と同じように書類を開きます。軽く、速く、じゃまをしません。助けが欲しいときは、気になる箇所を選ぶだけ。サイドバーに引用されるので、そのまま質問したり、翻訳したり、説明を求めたりできます。AI は書類全体を踏まえて答えます。隣で一緒に読んでくれる先生や専門家のように。

**Glossar は、あなたの代わりに考えるのではなく、あなたが考える手助けをします。** 読んだ内容を理解するための道具であり、AI はそばにいる助手です。あなたはページに集中し、考えるのは自分自身。AI は、結論を押しつけるのではなく、尋ねられたときに説明し、翻訳し、答えます。

## 機能

- **選択 → 引用 → 質問。** テキストを選ぶとサイドバーに表示されます。質問するか、「Translate」または「Explain」を押します。続けての質問も文脈を引き継ぎます。
- **囲んで質問。** 図表や画像を四角で囲んで、そのまま質問できます。
- **バイリンガル読書。** 原文の各段落の下に翻訳を表示します。翻訳先の言語はワンクリックで切り替えられます。
- **読書パートナーの役割。** パートナー、先生、専門家、または自分で決めた役割から選べます。書類全体のワンクリック要約にも対応します。
- **ノート。** 役に立った回答を、書類ごとの Markdown ノートに保存できます。ページへのリンク付きです。
- **共有。** 共有ボタンからノートを書き出せます。Markdown として保存、Obsidian の保管庫に保存、または Feishu や Word などのアプリ用にコピーできます。
- **PDF だけではありません。** PDF、Word（.docx）、EPUB、Web ページ（Safari の「共有」→ Glossar）を開けます。
- **ガイド付きセットアップ。** 親切なガイドが設定画面の上に浮かび、AI を設定するためにクリックする場所を一つずつ示します。短いツアーでは、選択・引用・質問のしかたを紹介します。どちらもいつでもやり直せます。
- **あなたの言語で回答。** 回答は Mac の言語に合わせます。設定で中文または English を選ぶこともできます。
- **ページのサムネール、タブ、検索**に対応し、インターフェイスは英語と簡体字中国語で利用できます。

## AI モデル

**Settings → Model**（設定 → モデル）で選びます。または **Restart AI Setup Guide**（AI セットアップガイドを再開）をクリックして、ガイドに従ってください。

- **API:** Claude、または OpenAI 互換のサービスを、ご自身の API キーで利用します。
- **AI Bot:** Mac にすでにある AI アプリ（Claude Code、Codex、Gemini など）を使います。Glossar が見つけたアプリを一覧表示します。それ以外のアプリは、名前を入力して **Set Up**（設定）をクリックしてください。
- **ローカルモデル:** お使いの Mac やローカルネットワーク上の LM Studio または Ollama を使います。データがネットワークの外に出ることはありません。Mac の性能が十分かどうかも Glossar が教えてくれます。

## プライバシー

- API キーは macOS のキーチェーンに保存されます。
- Glossar が接続するのは、あなたが選んだモデルのサービスだけです。GitHub へは、**Check for Updates**（アップデートを確認）をクリックしたときにだけ接続します。アカウント登録も、解析も、トラッキングもありません。
- ノートは `~/Documents/Glossar Notes` に保存される、プレーンな Markdown ファイルです。

## インストール

**動作環境:** Apple シリコン（M1 以降）搭載の Mac と、macOS 27 以降。

1. [Releases](https://github.com/mitsuchikun-ctrl/glossar/releases/latest) ページから最新の `Glossar-<version>.dmg` をダウンロードします。
2. 開いて、**Glossar** を **アプリケーション** にドラッグします。
3. 初めて開くとき、macOS が「開発元を検証できません」と警告します。このビルドは Apple の公証を受けていないためです。**システム設定 → プライバシーとセキュリティ**を開き、下へスクロールして**このまま開く**をクリックしてください。必要なのは最初の一度だけです。

ターミナルを使う場合は次のとおりです。

```sh
xattr -dr com.apple.quarantine /Applications/Glossar.app
```

## ソースからビルド

Apple シリコンの Mac（macOS 27）に、/Applications にインストールした Xcode 27 が必要です。

```sh
./build.sh release   # builds build/Glossar.app
./build.sh test      # runs the test suite
```

アプリはお使いの Mac 用にアドホック署名されます。ご自身の証明書で署名するには、`AIR_SIGN_IDENTITY` に Developer ID を設定してください。

プロジェクトは 2 つのターゲットを持つ Swift パッケージです。`ReaderCore`（書類、AI プロバイダ、ノート。UI なし）と `AIReader`（SwiftUI アプリ）です。「共有」→ Glossar の機能拡張は `Extensions/GlossarShare` にあります。

## ライセンス

Copyright © 2026 the Glossar authors.

Glossar はフリーソフトウェアです。Free Software Foundation が公表した GNU General Public License のバージョン 3、または（任意で）それ以降のバージョンの条件のもとで、再配布および改変できます。有用であることを願って配布されますが、いかなる保証もありません。全文は [LICENSE](LICENSE) をご覧ください。

## ステータス

最新バージョン: 0.4.1。フィードバックや不具合の報告は [Issues](../../issues) までお寄せください。

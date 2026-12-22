<p align="center"><img src="docs/icon.png" width="128" alt="Glossar 아이콘"></p>

<h1 align="center">Glossar</h1>
<p align="center">AI 독서 파트너와 함께 읽는, 조용한 Mac 리더.</p>
<p align="center"><a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <b>한국어</b> · <a href="README.es.md">Español</a> · <a href="README.fr.md">Français</a></p>

<p align="center"><a href="https://github.com/mitsuchikun-ctrl/glossar/releases/latest"><b>⬇ 최신 버전 다운로드</b></a><br><sub>Apple 실리콘 · macOS 27 이상</sub></p>

<p align="center"><img src="docs/screenshot.png" width="800" alt="AI 사이드바에 문장이 인용된 Glossar"></p>

Glossar는 조용히 몰입할 수 있는 리더입니다. 복잡한 것도, 방해하는 것도 없이 오직 당신과 페이지만 있습니다.

Preview처럼 문서를 엽니다. 가볍고 빠르며 방해하지 않습니다. 도움이 필요할 때는 원하는 구절을 선택하기만 하면 사이드바에 인용되어, 바로 질문하거나 번역하거나 설명을 요청할 수 있습니다. AI는 문서 전체를 염두에 두고 답합니다. 곁에서 함께 읽어 주는 선생님이나 전문가처럼요.

**Glossar는 당신 대신 생각하지 않고, 당신이 생각하도록 돕습니다.** 읽은 내용을 이해하기 위한 도구이며, AI는 곁에서 돕는 조력자입니다. 당신은 페이지에 집중하고 생각은 직접 합니다. AI는 결론을 건네는 대신, 당신이 물을 때 설명하고 번역하고 답합니다.

## 기능

- **선택 → 인용 → 질문.** 텍스트를 선택하면 사이드바에 나타납니다. 질문하거나 Translate 또는 Explain을 누르세요. 이어지는 질문도 맥락을 유지합니다.
- **영역을 지정해 질문.** 차트, 표, 그림 둘레에 상자를 그려 바로 질문할 수 있습니다.
- **이중 언어 읽기.** 각 문단 아래에 번역을 함께 보여 주며, 번역 언어는 한 번의 클릭으로 바꿀 수 있습니다.
- **독서 파트너 역할.** 파트너, 선생님, 전문가 또는 직접 정한 역할을 고를 수 있고, 문서 전체를 한 번에 요약해 줍니다.
- **노트.** 유용한 답변을 문서별 Markdown 노트 파일에 저장합니다. 페이지로 돌아가는 링크가 함께 담깁니다.
- **공유.** 공유 버튼으로 노트를 내보냅니다. Markdown으로 저장하거나, Obsidian 보관소에 저장하거나, Feishu·Word 등 다른 앱에 붙여 넣을 수 있도록 복사할 수 있습니다.
- **PDF만이 아닙니다.** PDF, Word(.docx), EPUB, 웹 페이지(Safari의 공유 → Glossar)를 열 수 있습니다.
- **안내형 설정.** 친절한 안내가 설정 화면 위에 떠서 AI를 설정하기 위해 눌러야 할 곳을 하나씩 알려 주고, 짧은 둘러보기에서는 선택, 인용, 질문하는 방법을 보여 줍니다. 둘 다 언제든 다시 시작할 수 있습니다.
- **내 언어로 답변.** 답변은 Mac의 언어를 따르며, 설정에서 中文 또는 English를 고를 수도 있습니다.
- **페이지 썸네일, 탭, 검색**을 지원하며, 인터페이스는 영어와 중국어 간체로 제공됩니다.

## AI 모델

**Settings → Model**(설정 → 모델)에서 선택하세요. 또는 **Restart AI Setup Guide**(AI 설정 안내 다시 시작)를 클릭하고 안내를 따르세요.

- **API:** Claude 또는 OpenAI 호환 서비스를 본인의 API 키로 사용합니다.
- **AI Bot:** Mac에 이미 있는 AI 앱(예: Claude Code, Codex, Gemini)을 사용합니다. Glossar가 찾아낸 앱을 목록으로 보여 주며, 그 밖의 앱은 이름을 입력하고 **Set Up**(설정)을 클릭하세요.
- **로컬 모델:** 내 Mac 또는 로컬 네트워크의 LM Studio나 Ollama를 사용합니다. 어떤 데이터도 내 네트워크 밖으로 나가지 않습니다. Mac의 성능이 충분한지도 Glossar가 알려 줍니다.

## 개인정보 보호

- API 키는 macOS 키체인에 저장됩니다.
- Glossar는 사용자가 선택한 모델 서비스에만 연결하며, GitHub에는 **Check for Updates**(업데이트 확인)를 클릭할 때만 연결합니다. 계정, 분석, 추적은 없습니다.
- 노트는 `~/Documents/Glossar Notes`에 저장되는 일반 Markdown 파일입니다.

## 설치

**요구 사항:** Apple 실리콘(M1 이상) Mac과 macOS 27 이상.

1. [Releases](https://github.com/mitsuchikun-ctrl/glossar/releases/latest) 페이지에서 최신 `Glossar-<version>.dmg`를 내려받습니다.
2. 파일을 열고 **Glossar**를 **응용 프로그램**으로 드래그합니다.
3. 처음 열면 macOS가 개발자를 확인할 수 없다는 경고를 표시합니다. 이 빌드가 Apple의 공증을 받지 않았기 때문입니다. **시스템 설정 → 개인정보 보호 및 보안**을 열고 아래로 스크롤하여 **그래도 열기**를 클릭하세요. 처음 한 번만 하면 됩니다.

터미널을 사용하려면 다음과 같이 합니다.

```sh
xattr -dr com.apple.quarantine /Applications/Glossar.app
```

## 소스에서 빌드

macOS 27이 설치된 Apple 실리콘 Mac에서, /Applications에 설치된 Xcode 27이 필요합니다.

```sh
./build.sh release   # builds build/Glossar.app
./build.sh test      # runs the test suite
```

앱은 사용하는 Mac용으로 임시(ad hoc) 서명됩니다. 본인의 인증서로 서명하려면 `AIR_SIGN_IDENTITY`에 Developer ID를 설정하세요.

이 프로젝트는 두 개의 타깃으로 이루어진 Swift 패키지입니다. `ReaderCore`(문서, AI 제공자, 노트. UI 없음)와 `AIReader`(SwiftUI 앱)입니다. 공유 → Glossar 확장 기능은 `Extensions/GlossarShare`에 있습니다.

## 라이선스

Copyright © 2026 the Glossar authors.

Glossar는 자유 소프트웨어입니다. Free Software Foundation이 발표한 GNU General Public License 버전 3, 또는 (선택에 따라) 그 이후 버전의 조건에 따라 재배포하거나 수정할 수 있습니다. 유용하기를 바라며 배포되지만, 어떠한 보증도 제공하지 않습니다. 전문은 [LICENSE](LICENSE)를 참고하세요.

## 상태

최신 버전: 0.4.1. 의견과 버그 신고는 [Issues](../../issues)에서 환영합니다.

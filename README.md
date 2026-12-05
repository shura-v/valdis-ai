<p align="center">
  <a href="https://apps.apple.com/app/id6757744130">
    <img src="Valdis/Assets.xcassets/LlamaSpeaking.appiconset/icon_256x256.png" alt="Valdis on the App Store" width="128" height="128" />
  </a>
</p>

<h1 align="center">Valdis</h1>

<p align="center">
  Native local-first AI companion for <strong>macOS</strong>, <strong>iOS</strong>, and <strong>iPadOS</strong>.<br />
  Swift 6 · SwiftUI · RealityKit · Vapor · On-device voice · Zero telemetry.
</p>

<p align="center">
  <a href="https://valdis.app">Website</a> ·
  <a href="https://apps.apple.com/app/id6757744130">App Store</a> ·
  <a href="https://github.com/shura-v/valdis-ai/releases/latest">macOS Download</a> ·
  <a href="https://github.com/shura-v/valdis-ai/issues/new/choose">Issues</a> ·
  <a href="https://valdis.app/faq">FAQ</a> ·
  <a href="https://valdis.app/privacy">Privacy</a>
</p>

<p align="center">
  <img src="images/macos-avatar.png" alt="Valdis 3D voice avatar on macOS" height="330" />
  &nbsp;
  <img src="images/macos-chat.png" alt="Valdis chat with image attachments on macOS" height="330" />
</p>

---

## Highlights

- **Native Apple experience:** 100% Swift 6 and SwiftUI for **macOS 15.6+** and **iOS/iPadOS 18.6+** (no Electron or WebView shell).
- **Flexible LLM backends:** Apple Foundation Models (offline on-device) plus any local or cloud HTTP LLM via standard **OpenAI Chat Completions**, **OpenAI Responses**, or **Anthropic Messages** APIs (oMLX, Ollama, LM Studio, OpenRouter, etc.).
- **Walk & Talk voice pipeline:** on-device speech-to-text and text-to-speech powered by **WhisperKit** and **TTSKit** alongside Apple system voices, with background audio support.
- **Mac ↔ iPhone/iPad sync:** macOS runs a built-in **Vapor** REST + WebSocket server so your iPhone/iPad can use your Mac's local models and stay in sync over LAN or Tailscale.
- **3D avatar with lip-sync:** powered by **RealityKit** and Reality Composer Pro (`Packages/ValdisRealityContent`).
- **Tools & MCP:** device tools (date/time, nearby places) and remote HTTP **Model Context Protocol (MCP)** tool servers with Keychain-stored OAuth/headers.
- **Privacy-first:** no telemetry, analytics, or default data collection.

## Architecture

| Path | Responsibility |
|---|---|
| [`Valdis/Features/`](Valdis/Features) | SwiftUI views and TCA reducers (`Main`, `Chat`, `ChatConversation`, `Setup`, `Avatar`, `About`) |
| [`Valdis/Core/`](Valdis/Core) & [`Valdis/Core/v2/`](Valdis/Core/v2) | Domain models, `AppError`, SwiftData single-writer persistence, capability sessions (`CapabilitySessionRegistry`), LLM/STT/TTS capabilities, tools, MCP, and history sync |
| [`Valdis/ServerRuntime/`](Valdis/ServerRuntime) | In-process macOS Vapor REST + WebSocket server for companion iOS/iPadOS clients |
| [`Packages/ValdisRealityContent/`](Packages/ValdisRealityContent) | Local Reality Composer Pro Swift package with 3D avatar assets |
| [`docs/architecture.md`](docs/architecture.md) & [`openspec/`](openspec) | Subsystem design notes, invariants, interactive inference diagram, and specs |

## Building from Source

### Requirements

- macOS with Xcode supporting **Swift 6** and **macOS 15.6+ / iOS 18.6+** SDKs.

### Steps

1. Clone the repository and open `Valdis.xcodeproj` in Xcode:
   ```bash
   git clone https://github.com/shura-v/valdis-ai.git
   cd valdis-ai
   open Valdis.xcodeproj
   ```
2. Wait for Swift Package Manager to resolve dependencies (all remote packages are public).
3. In Xcode → **Valdis** target → **Signing & Capabilities**:
   - Change **Team** (`DEVELOPMENT_TEAM`) to your own Apple Developer team (or personal team).
   - Change **Bundle Identifier** (`PRODUCT_BUNDLE_IDENTIFIER`) from `app.valdis` to your own unique identifier.
   - Remove or update the **Associated Domains** capability in `Valdis/Valdis.entitlements` / `Valdis/ValdisDebug.entitlements` if your signing team does not own `valdis.app`.
4. Build and run the `Valdis` scheme for macOS or iOS.

### Running Tests

```bash
make test
```

## Reporting Issues & Debug Logging

1. Search [existing issues](https://github.com/shura-v/valdis-ai/issues) first.
2. Open a [Bug report or Feature request](https://github.com/shura-v/valdis-ai/issues/new/choose).
3. For crashes or bugs, copy diagnostics from **Valdis → About Valdis → Copy diagnostics** (macOS) or **Settings → About → Copy diagnostics** (iOS/iPadOS).

Valdis also includes an optional **Debug logging** toggle (restart after enabling, then click **Copy logs**). Logs exclude prompts, message content, context, tokens, and secrets.

| macOS: Enable | iOS/iPadOS: Enable |
|---|---|
| <img src="images/mac-debug-mode.png" alt="macOS Debug logging toggle" height="360" /> | <img src="images/ios-debug-mode.png" alt="iOS/iPadOS Debug logging toggle" height="360" /> |

| macOS: Copy logs | iOS/iPadOS: Copy logs |
|---|---|
| <img src="images/mac-logs-copy-button.png" alt="macOS Copy logs button" height="360" /> | <img src="images/ios-logs-copy-button.png" alt="iOS/iPadOS Copy logs button" height="360" /> |

## Reset flags (macOS)

If Valdis behaves unexpectedly after an update, or when asked by a maintainer, you can start from a clean state using launch flags.

> **Warning:** These flags permanently delete the selected local data and cannot be undone.

- `--reset-settings` — resets app settings
- `--reset-data` — resets provider instances, model selections, and cached state
- `--reset-history` — clears chat history

```bash
# Via Launch Services
open -a Valdis --args --reset-data --reset-settings --reset-history

# Directly via binary
/Applications/Valdis.app/Contents/MacOS/Valdis --reset-data --reset-settings --reset-history
```

## Security

Do **not** open a public issue for security vulnerabilities. Email `security@valdis.app` — see [SECURITY.md](SECURITY.md) for our security policy and reporting guidelines.

## Contributing

Contributions are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md) for code guidelines and the App Store contributor license grant.

## License

- **Source code:** [GNU Affero General Public License v3.0 (AGPL-3.0)](LICENSE)
- **3D avatar assets & branding:** licensed separately — see [LICENSE-ASSETS.md](LICENSE-ASSETS.md)

## Thanks ❤️

Valdis builds on open-source work from the Apple and local-AI ecosystem:

- **[AnyLanguageModel](https://github.com/huggingface/AnyLanguageModel)** — unified Swift interface for language models
- **[MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk)** — Model Context Protocol support in Swift
- **[Argmax OSS](https://github.com/argmaxinc/argmax-oss-swift)** (**WhisperKit** & **TTSKit**) — on-device speech-to-text and text-to-speech
- **[The Composable Architecture](https://github.com/pointfreeco/swift-composable-architecture)** — state management and app architecture in Swift
- **[Vapor](https://github.com/vapor/vapor)** — WebSocket & REST server backend on macOS
- **[MarkdownView](https://github.com/Lakr233/MarkdownView)** (by Lakr Aream) — native streaming Markdown rendering

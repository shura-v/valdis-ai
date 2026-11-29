Valdis is a fully native Swift app for macOS and iOS, built from scratch specifically for Apple’s native stack (Swift/SwiftUI + RealityKit + Vapor). It is NOT a WebView wrapper and NOT a repackaged template.

Valdis is a local-first AI chat and voice companion that keeps one conversation across Mac and iPhone/iPad: your Mac app can run as a local server (connecting to any user-configured local or cloud LLM endpoint over standard HTTP APIs) and sync to iPhone/iPad clients via a built-in Vapor server (REST + WebSocket) over LAN/VPN/Tailscale, with an optional on-device mode via Apple Foundation Models for offline replies on supported devices.

Location (When In Use), Location (Always), and Background Modes (Audio) are used to support Valdis’s Walk & Talk hands-free experience. The app is designed for voice use while walking, including in the background, so users can continue a conversation and ask location-aware questions such as what’s interesting nearby. Location is only used for user-initiated nearby/place-related requests, and only if the user grants permission in iPhone or iPad settings. Background audio is required so voice interaction can continue while the app is in the background.

Quick verification (single device)
1) Enable Apple Intelligence (Settings) on a supported device.
2) Open Valdis → Settings → LLM → select Apple Foundation Models (on-device).
3) Send a message → confirm reply works offline (no network required).
4) Optional: Walk & Talk → tap mic → confirm on-device transcription + spoken reply.

Native implementation (key points)
- UI: 100% SwiftUI (no HTML/JS UI, no WKWebView shell).
- Chat rendering: MarkdownView (native Swift/CoreText Markdown renderer), not a web renderer.
- Avatar: RealityKit 3D scene + animations.
- Voice: on-device speech-to-text via WhisperKit and on-device text-to-speech via TTSKit alongside Apple system voices (audio processed locally).
- macOS local server: Swift + Vapor (local REST + WebSocket server for iPhone/iPad client connectivity, inference requests, and real-time sync).
- Networking: native Apple APIs + standard HTTP LLM APIs (OpenAI Chat Completions, OpenAI Responses, Anthropic Messages) for user-configured local or cloud servers, plus optional user-configured remote MCP tool servers (HTTPS with OAuth or custom headers). Cross-device client/server connectivity uses Vapor (REST + WebSocket).

How to verify this is native (reviewer checklist)
- No WebView UI; the app is SwiftUI.
- Avatar view is RealityKit.
- Local server runs in-process on macOS (Swift + Vapor). All external network requests are user-initiated by provider or MCP server configuration.

Cross-device (optional)
- iPhone/iPad clients can use the “Valdis on your Mac” provider for continuity.
- The Mac app starts a local Vapor server (REST + WebSocket); iPhone/iPad clients connect to it over LAN/VPN/Tailscale.
- Setup guide: https://valdis.app/tailscale

Privacy:
https://valdis.app/privacy

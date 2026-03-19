Valdis is a fully native Swift app for macOS and iOS, built from scratch specifically for Apple’s native stack (Swift/SwiftUI + RealityKit + Vapor). It is NOT a WebView wrapper and NOT a repackaged template.

Valdis is a local-first AI chat + voice companion that keeps one conversation across Mac and iPhone/iPad: your Mac can host inference (local Ollama/LM Studio) and sync to iPhone/iPad via a built-in local Vapor server (REST + WebSocket) over LAN/VPN/Tailscale, with an optional on-device mode via Apple Foundation Models for offline replies on supported devices.

Location (When In Use), Location (Always), and Background Modes (Audio) are used to support Valdis’s Walk & Talk hands-free experience. The app is designed for voice use while walking, including in the background, so users can continue a conversation and ask location-aware questions such as what’s interesting nearby. Location is only used for user-initiated nearby/place-related requests, and only if the user grants permission in iPhone or iPad settings. Background audio is required so voice interaction can continue while the app is in the background.

Quick verification (single device)
1) Enable Apple Intelligence (Settings) on a supported device.
2) Open Valdis → select Apple Foundation Models (on-device).
3) Send a message → confirm reply works offline (no network required).
4) Optional: Walk & Talk → tap mic → confirm on-device transcription + spoken reply.

Native implementation (key points)
- UI: 100% SwiftUI (no HTML/JS UI, no WKWebView shell).
- Chat rendering: MarkdownUI (native), not a web renderer.
- Avatar: RealityKit 3D scene + animations.
- Voice: on-device speech-to-text via WhisperKit (audio processed locally).
- macOS local backend: Swift + Vapor (local REST + WebSocket server for iPhone/iPad connectivity, inference requests, and real-time sync).
- Networking: native Apple APIs + OpenAI-compatible HTTP for selected providers (e.g. local Ollama / LM Studio). Cross-device connectivity uses Vapor (REST + WebSocket).

How to verify this is native (reviewer checklist)
- No WebView UI; the app is SwiftUI.
- Avatar view is RealityKit.
- Local backend is in-process on macOS (Swift + Vapor). Network access is user-initiated by provider choice.

Cross-device (optional)
- iPhone/iPad can use the “Your Mac” provider (Mac-hosted backend) for continuity.
- The Mac app starts a local Vapor server (REST + WebSocket); iPhone/iPad connect to it over LAN/VPN/Tailscale.
- Setup guide: https://valdis.app/tailscale

Privacy:
https://valdis.app/privacy

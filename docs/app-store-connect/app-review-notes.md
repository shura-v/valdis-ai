Valdis is a fully native Swift AI companion for macOS and iOS (Swift/SwiftUI + modern RealityKit) — not a WebView wrapper and not a repackaged template.

## Core idea (how it’s used)
Valdis is built around a simple daily loop — one conversation that continues across devices and connectivity:
- At home: you chat on your Mac (text or voice). The Mac runs the backend (local Ollama by default; you can also switch to Apple Foundation Models where supported or to a cloud provider).
- On the go: you continue the same conversation on iPhone. When iPhone uses “Your Mac” as the provider, it stays in sync with the Mac in real time.
- Offline (e.g. airplane / no internet): you switch to Apple Foundation Models on supported Apple Intelligence devices and keep going offline.
- Back online (on iPhone): switch back to “Your Mac” provider or to a cloud provider and keep going with the same context — no reset.
- Back home (on Mac): open Valdis and continue the same conversation on your Mac backend — no reset.

## What stands out
- Built for continuity: one conversation across iPhone ↔ Mac (real-time when using “Your Mac” provider), and Mac ↔ Mac between users when enabled.
- Apple Foundation Models (on-device LLM replies) on supported devices with Apple Intelligence enabled.
- A RealityKit-based 3D avatar with lip-sync + animations (in voice mode).
- On-device speech-to-text via WhisperKit (audio is processed locally).

## Quick verification (90 seconds)
1) macOS: open Valdis → enable Sync / start the built-in server.
2) iOS: select the “Your Mac” provider → connect to the Mac.
3) Send a text message on iPhone → confirm it appears on Mac (real-time continuity).
4) Switch provider (Mac ↔ on-device ↔ cloud, depending on availability) → continue the same conversation without resetting.
5) Walk & Talk: tap the microphone → speak → WhisperKit transcribes on-device → Valdis replies via system TTS → the avatar lip-syncs/animates.

## Platforms / providers
- macOS runs standalone (local Ollama by default).
- On iOS, the default provider is “Your Mac” (the user’s Mac app backend) when available.
- Users can also switch to:
  - on-device Apple Foundation Models (where supported), or
  - a cloud provider (bring your own key).

## Apple Foundation Models (on-device)
- When supported, Valdis can use Apple Foundation Models on iPhone/iPad for on-device LLM replies.
- Requires Apple Intelligence enabled in Settings.
- If not available, the app continues to work using the selected backend/provider.
- This enables offline usage (e.g. no internet, no Mac server).

## Sync / continuity
- Sync supports continuity across devices, including iPhone ↔ Mac (via “Your Mac” provider) and Mac ↔ Mac between users when enabled.
- When enabled, sync uses a built-in WebSocket server running on the user’s Mac (user-initiated).
- Users can connect over local network, VPN, or Tailscale (recommended but not required).

## Background audio
- When voice recording is active, Valdis keeps the audio session active so STT/TTS can continue in the background.
- Users can stop recording to end background audio.

## Testing notes
- The app can be used on a single device (Mac-only or iPhone-only).
- Cross-device sync requires both devices.
- Walk & Talk (voice + avatar) works without sync — designed for hands-free use while walking.

## Diagnostics
- Valdis → About → Copy system info (version/build/device; no content or usage data).
- When Debug logging is enabled, users can copy recent app logs (no prompts, context, message text, or audio).

## Privacy / pricing (bonus)
- Free app: no paywall.
- Zero telemetry: no analytics and no crash reporting.
- On-device speech-to-text (WhisperKit). Audio is processed locally (not uploaded).
- Cloud providers (bring your own key): used only if the user explicitly enables/selects a provider.
  When enabled, user messages (and conversation context) are sent to the selected provider.

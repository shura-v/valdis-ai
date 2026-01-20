# App Review Information

Valdis is a free app with no paywall and zero telemetry (no analytics, no crash reporting).

Valdis is a native Swift AI assistant for macOS and iOS.

- macOS runs standalone (local Ollama by default).
- On iOS, the default provider is “Your Mac” (the user’s Mac app backend) when available; users can switch to standalone/on-device or a cloud provider.

Privacy

- Zero telemetry: no analytics and no crash reporting.
- On-device speech-to-text (WhisperKit). Audio is processed locally.
- Optional cloud providers: used only if the user explicitly enables/selects a provider.
  When enabled, user messages (and conversation context) are sent to the selected provider.

Apple Foundation Models (on-device)

- If supported on the device, Valdis can use Apple Foundation Models on iPhone.
- Requires Apple Intelligence enabled in Settings.
- Optional; if not available, the app continues to work using the selected backend/provider.
- iOS can also run fully offline without a Mac server or cloud providers by using Apple Foundation Models where available.

Sync

- Sync is enabled when using the “Your Mac” provider (iPhone ↔ Mac).
- When enabled, sync uses a WebSocket server running on the user’s Mac (user-initiated, local network only).
- Users can connect over local network, VPN, or Tailscale (recommended but not required; no account or VPN required).

Background audio

- When voice recording is active, Valdis keeps the audio session active so STT/TTS can continue in the background.
- Users can stop recording to end background audio.

Testing notes

- The app can be used on a single device (Mac-only or iPhone-only).
- Cross-device sync requires both devices.

Diagnostics

- Valdis → About → Copy system info (version/build/device; no content or usage data).
- When Debug logging is enabled, users can copy recent app logs (no prompts, context, or message text).

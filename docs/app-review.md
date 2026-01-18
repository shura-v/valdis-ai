# App Review Information

Valdis is a free app with no paywall and zero telemetry (no analytics, no crash reporting).
Valdis is a native Swift AI assistant for macOS and iOS. The Mac app can run
standalone, and optional iPhone<->Mac sync uses a WebSocket server running on
the user's Mac.

DEFAULTS

- macOS: runs local Ollama by default.
- iOS: uses the user's Mac as the backend by default.

APPLE FOUNDATION MODELS (ON-DEVICE)

- If supported on the device, Valdis can use Apple Foundation Models on iPhone
  (requires Apple Intelligence enabled in Settings).
- This is optional; if not available, the app continues to work using the
  selected backend/provider.

SYNC

- Sync is OFF by default.
- When enabled, iPhone<->Mac sync uses a WebSocket server running on the user's Mac.
- Users can connect over local network, VPN, or Tailscale; Tailscale is
  recommended but not required.

CLOUD PROVIDERS

- Optional. Used only if the user explicitly enables/selects a provider.
- When enabled, user messages (and context) are sent to the selected provider.

TESTING NOTES

- The app can be used on a single device (Mac-only or iPhone-only). Cross-device
  sync requires both devices.

DIAGNOSTICS

- Valdis -> About -> Copy diagnostics (version/build/device).

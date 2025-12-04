# Vapor WebSocket frame limits

We hit `closeCode=messageTooLarge` when sending a ~590 KB `conversation.items.create` over tailscale. Despite DERP’s ~1 MiB allowance, Vapor’s default WebSocket server upgrader caps incoming frames at 16 KiB (`WebSocketMaxFrameSize.default` in `RoutesBuilder+WebSocket.swift`, passed to `NIOWebSocketServerUpgrader`). We currently don’t override this in `RealtimeServer`, so any client frame larger than 16 KiB is rejected before DERP comes into play.

## Cleanup
- [x] Remove existing per-feature “lower payload limit” hints/guards so only the new flow remains.

## Add a unified flow for payload-too-large disconnects: detect in one transport place, handle in one UI place.
- [ ] In that flow, surface a single alert with a button that jumps to LLM provider settings.
- [ ] Raise `maxFrameSize` on the Vapor websocket endpoint to `ProviderDefaults.LLM.ServerBacked.defaultRealtimePayloadLimitBytes - 50_000` (≈850 KiB with current defaults) to stay under Serve/DERP ceilings.

## Chunking
- [ ] Implement chunking for `conversation.items.create` so text bodies never exceed the negotiated payload limit.
- [ ] Keep history/list chunking as-is; this issue affects unchunked events.

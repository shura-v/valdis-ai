# Vapor WebSocket frame limits

We hit `closeCode=messageTooLarge` when sending a ~590 KB `conversation.items.create` over tailscale. Despite DERP’s ~1 MiB allowance, Vapor’s default WebSocket server upgrader caps incoming frames at 16 KiB (`WebSocketMaxFrameSize.default` in `RoutesBuilder+WebSocket.swift`, passed to `NIOWebSocketServerUpgrader`). We currently don’t override this in `RealtimeServer`, so any client frame larger than 16 KiB is rejected before DERP comes into play.

## Execution order
- [x] Cleanup
- [x] Implement and test failure blocks first (at current frame limits) to validate disconnect handling.
- [x] Then build the unified payload-too-large flow (alert + raised `maxFrameSize`).
- [ ] Finish with `conversation.items.create` chunking.

## Cleanup
- [x] Remove existing per-feature “lower payload limit” hints/guards so only the new flow remains.

## Add a unified flow for payload-too-large disconnects: detect in one transport place, handle in one UI place.
- [x] In that flow, surface a single alert with a button that jumps to LLM provider settings.
- [x] Raise `maxFrameSize` on the Vapor websocket endpoint to match the server-backed payload default (≈900 KiB) to stay under Serve/DERP ceilings.
- [x] Expose a lazy payload-limit slider in server-backed setup (min 100 KiB, max = `maxPayloadSizeBytes`), committing only on release.

### Outstanding issues
- [ ] Alert flow is unwired: realtime block detection (history/list/message) only skips sends; no call to `AlertClient`, so payload-too-large blocks surface as silent failures instead of the planned alert.
- [ ] Block records do not capture/display a reason (request kind, size) to feed the alert copy/button.
- [ ] Payload-too-large detection still hinges on disconnect + pending sends; we never observe the websocket close code/reason to trigger the alert immediately.
- [ ] Alert copy should explicitly mention the realtime payload limit and point users to the LLM provider settings slider.

## Failure blocks (server-backed websocket only)
- [x] If the connection drops after we send `history.sync.request` while previously connected, block further history sync attempts for the current `ProviderSnapshot`.
- [x] If the connection drops after we send `conversation.list.request` while previously connected, block further list sync attempts for the current `ProviderSnapshot`.
- [x] If the connection drops after we send `conversation.items.create` while previously connected, block further message create attempts for the current `ProviderSnapshot`.
- [x] Do not block other flows; blocks clear immediately when the active `ProviderSnapshot` changes (any field change, not just id).
- [x] Add logging for entering/leaving each block so we can trace why retries are suppressed.

### Plan
- [x] Build a tiny block registry actor beside the server-backed websocket transport, keyed by current `ProviderSnapshot`; it offers `recordDisconnectAfterSend(kind, snapshot, conversationID)`, `isBlocked(kind, conversationID)`, and `updateSnapshot(newSnapshot)`. Clearing triggers on any snapshot change (id or config).
- [x] Expose the registry through a dependency client (`RealtimeBlocksClient`) consumed by the three callers: history sync, conversation list sync, and `ServerBackedMessageFacet` for `conversation.items.create`.
- [x] Transport hook: when a tracked event is sent while connected, mark it pending; clear pending on response; if the websocket transitions connected → disconnected with pending kinds, call `recordDisconnectAfterSend` for those kinds.
- [x] Callers check `isBlocked` before sending; if blocked they skip send and rely on logs (no UI surfacing).
- [x] Tests: pending-kind tracking (send/response), blocking on disconnect, and unblock on snapshot change.

## Chunking
- [ ] Implement chunking for `conversation.items.create` so text bodies never exceed the negotiated payload limit.
- [ ] Keep history/list chunking as-is; this issue affects unchunked events.

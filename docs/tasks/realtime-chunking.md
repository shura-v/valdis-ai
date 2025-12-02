## Chunk oversized realtime payloads

**Chunk size:** outbound realtime frames must cap payload payloads at **900 KiB**. This leaves a ~14% safety margin under Tailscale’s hard 1 MiB DERP limit (see [`tailscale/derp/derp.go`](https://github.com/tailscale/tailscale/blob/v1.78.3/derp/derp.go#L35) and [`tailscale/derp/derp_client.go`](https://github.com/tailscale/tailscale/blob/v1.78.3/derp/derp_client.go#L142-L155)), so our websocket never trips `messageTooLarge` (1009) when Serve/Funnel proxies frames through DERP. The limit is entirely a **client-side** knob (stored in `AppSettings`), and every request must restate it; the server never persists per-client caps.

The server-backed realtime channel currently ships large objects (notably `history.sync.request`) as single websocket frames. Tailscale Serve / Funnel enforce ~1 MiB limits on WebSocket frames and HTTP requests, so the Mac-hosted realtime server closes each connection with `closeCode=messageTooLarge` before the iPhone ever sees a response. We need to stream bulk payloads in chunks so the websocket survives large syncs and list reloads.

### Goals

1. [x] **History chunks** — `HistoryClientActor.executeSync` should break the durable message list into byte-size-constrained chunks (single ceiling) and send multiple `HistorySyncRequestEvent`s per conversation. Include the `ConversationSnapshot` only once (first chunk) to keep later frames small.
2. [x] **Cursor progression** — after each `history.sync.response`, advance the cursor and emit a follow-up request if more messages remain. Ensure we still honor `SessionPolicy.requestTimeout` per chunk.
3. [x] **Conversation list batching** — `ConversationCommandsClient.requestList` currently forwards the entire `conversation.list.response` (all metadata + latest activity) as a single websocket frame. Introduce chunking so big inboxes don’t breach Serve’s limit. UI should show partial results while additional pages stream in.
4. [x] **Server compatibility** — `RealtimeRoutes.handleHistorySyncRequest` already accepts arbitrary subsets, and list handlers can accept `pageToken` or cursor metadata. Add coverage confirming multiple sequential requests append data correctly and don’t re-send duplicates.
5. [x] **Transport discipline** — stay on the shared websocket transport; no REST fallback. All chunk dispatching must reuse the lease from `CapabilitySessionsClient` so retries/buffers stay aligned.
6. [x] **Unit tests** — add coverage in `HistoryClient`/`HistoryPipeline` and `ChatListFeature`/`ConversationCommandsClient` tests that large histories or chat lists (> chunk size) result in multiple requests and that a proxy-enforced size cap no longer causes the session to drop. Include verification that `conversation` snapshots ship only once per history sync.
7. [x] **Disconnect guardrails** — if any sync/list refresh sees `RealtimeSessionEvent.disconnected`, mark that conversation as “blocked” until the next successful session handshake so we never hammer the transport with retries after DERP (or Tailscale Serve/Funnel) closes the socket due to payload size.
8. [ ] **Chunk negotiation** — every outbound `history.sync.request` / `conversation.list.request` must include the client’s current byte limit; server responders (`HistoryClientActor` on Mac + realtime routes) must split their replies accordingly so uploads and downloads agree on the 900 KiB ceiling. The server never caches those numbers per client—каждый запрос передаёт актуальный потолок.
9. [ ] **Manual retry UX** — for blocked histories/lists, expose a user-visible retry button; the first failure blocks automatically, but an explicit retry should either succeed or surface a clear error (“lower realtime payload limit in Settings”) instead of silently re-blocking.
10. [ ] **Per-provider payload limits** — move the realtime payload ceiling out of global AppSettings into `ProviderInstance` (e.g. a `ServerBackedParams` struct that is `Codable & Equatable & Sendable`) so each server-backed provider stores its own limit; plumb the new field through `ServerBackedSetupView`.

### Follow-ups / considerations

- Decide chunk size heuristics (e.g. 25 messages / 50 conversations) and make them configurable via `SessionPolicy` if we need to tune per environment. Store the 900 KiB ceiling in `AppSettings` (no adaptive throttling—just a single authoritative limit we can tweak per build/environment).
- Consider compressing message payloads in the future, but chunking should be enough for Serve’s 1 MiB ceiling.
- Monitor logging noise: chunked sync/list refresh will emit multiple `history_sync_outbound_messages` / `conversation_list_request` entries per conversation; ensure metadata includes chunk sequence IDs for debugging.
- Add a manual “Retry” affordance for blocked histories/lists: first failure blocks automatically, but explicit user retry should either succeed or surface a descriptive error (“lower realtime payload limit in Settings”), rather than silently re-blocking.
- Surface the realtime payload limit in `ServerBackedSetupView`/AppSettings so testers can lower it (e.g. to 500 KiB) without rebuilding the app.

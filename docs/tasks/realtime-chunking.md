## Chunk oversized realtime payloads

The server-backed realtime channel currently ships large objects (notably `history.sync.request`) as single websocket frames. Tailscale Serve / Funnel enforce ~1 MiB limits on WebSocket frames and HTTP requests, so the Mac-hosted realtime server closes each connection with `closeCode=messageTooLarge` before the iPhone ever sees a response. We need to stream bulk payloads in chunks so the websocket survives large syncs and list reloads.

### Goals

1. **History chunks** — `HistoryClientActor.executeSync` should break the durable message list into chunks (by count and/or byte size) and send multiple `HistorySyncRequestEvent`s per conversation. Include the `ConversationSnapshot` only once (first chunk) to keep later frames small.
2. **Cursor progression** — after each `history.sync.response`, advance the cursor and emit a follow-up request if more messages remain. Ensure we still honor `SessionPolicy.requestTimeout` per chunk.
3. **Conversation list batching** — `ConversationCommandsClient.requestList` currently forwards the entire `conversation.list.response` (all metadata + latest activity) as a single websocket frame. Introduce pagination or chunking so big inboxes don’t breach Serve’s limit. UI should show partial results while additional pages stream in.
4. **Server compatibility** — `RealtimeRoutes.handleHistorySyncRequest` already accepts arbitrary subsets, and list handlers can accept `pageToken` or cursor metadata. Add coverage confirming multiple sequential requests append data correctly and don’t re-send duplicates.
5. **Transport discipline** — stay on the shared websocket transport; no REST fallback. All chunk dispatching must reuse the lease from `CapabilitySessionsClient` so retries/buffers stay aligned.
6. **Unit tests** — add coverage in `HistoryClient`/`HistoryPipeline` and `ChatListFeature`/`ConversationCommandsClient` tests that large histories or chat lists (> chunk size) result in multiple requests and that a proxy-enforced size cap no longer causes the session to drop. Include verification that `conversation` snapshots ship only once per history sync.

### Follow-ups / considerations

- Decide chunk size heuristics (e.g. max 512 KiB or 25 messages / 50 conversations) and make them configurable via `SessionPolicy` if we need to tune per environment.
- Consider compressing message payloads in the future, but chunking should be enough for Serve’s 1 MiB ceiling.
- Monitor logging noise: chunked sync/list refresh will emit multiple `history_sync_outbound_messages` / `conversation_list_request` entries per conversation; ensure metadata includes chunk sequence IDs for debugging.

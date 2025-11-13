# History Pipeline Overview

This document summarizes the current history pipeline after the Stage B migration (November 2025). It distils the work captured in `docs/tasks/done/history-migration.md`, `history-durable-sync.md`, and `history-replay-after-disconnect.md`, focusing on the stable contracts we rely on today.

## Goals & Constraints

- Durable chat history lives in app storage (SwiftData) and mirrors the provider’s source of truth.
- Temp messages exist only until the server acknowledges them; they never appear in sync requests.
- The server already deduplicates by `message_id`. Never add extra “just in case” filters on the client: if the user sends the same payload 20 times with the same id, the server will coalesce it. Always pick the path that favours the user experience, even if it adds redundant work for the local server process.
- The history pipeline must survive reconnects, provider switches, and offline resume without duplicating messages or losing cursor progress.
- UI code should treat the history layer as passive: it triggers sync and displays storage contents, but temp replay and durability guarantees live inside the history clients.

## Key Components

- **HistoryClient / HistoryPipeline** – orchestrates sync, persistent cursor management, and temp replay. It communicates with the server via command events (`history.syncConversation`) and handles durable storage writes.
- **HistorySyncStateClient** – stores per-conversation cursors and flags such as “initial sync completed”.
- **CapabilitySessionsClient** – provides session state and lifecycle hooks for the history capability (Phase 1.5). For local providers, the history capability publishes `phase = .noop` so sync immediately resolves.
- **ServerBackedMessageFacet / LocalMessageFacet** – initiate message submissions once history is hydrated. They are responsible for enqueuing `conversation.items.create` (server-backed) or running local inference; history just guarantees the durable snapshot is ready.

> History sync runs only for server-backed providers. Local authority keeps its own history and HistoryClient resolves immediately with `.skipped`.

### HistoryState model

```swift
@Model
final class HistoryState {
    var conversationId: UUID
    var lastSyncAt: Date // UTC(0) по умолчанию
}
```

- Exactly one record per conversation in SwiftData.
- `lastSyncAt` advances only after a successful server acknowledgement.

## Sync Lifecycle

1. **Entry point** – `ChatConversationFeature` sets `historyPhase = .syncing` and calls `history.syncConversation(conversationID)` as soon as a conversation opens or reconnects.
2. **Capability check** – HistoryClient waits for `CapabilitySessionsClient` to report a usable history session. If the capability is absent or in `.noop`, the sync completes with status `.skipped`.
3. **Request build** – HistoryClient loads the durable diff since `HistorySyncState.lastSyncAt`, constructs a `HistorySyncRequest` containing only durable messages, and emits it over the command channel (`HistorySyncRequestEvent`). Temp messages are excluded.
4. **Response handling** – On `HistorySyncResponseEvent` HistoryClient batches updates into storage, applies the new cursor, and acknowledges temp messages. Durable writes happen atomically to avoid interleaving with UI mutations.
5. **Completion** – After persistence, HistoryClient marks the conversation’s initial sync flag as `true` (if this was the first successful sync) and returns `.success`. UI transitions `historyPhase` to `.idle`.
6. **Flush** – Once the phase is idle, `ChatConversationFeature` resumes the buffered temp queue: server-backed providers call `ServerBackedMessageFacet.submit`, local providers start the local inference pipeline.

### HistorySyncRequest contract

```
HistorySyncRequest {
    requestID: UUID
    conversationID: UUID
    lastSyncAt: Date
    messages: [MessageSnapshot] // durable-only diff
}
```

- The request may contain an optional list of locally durable messages newer than `lastSyncAt`.
- `TempMessage` records never leave the device; they are retried via the messaging pipeline after sync completes.

### HistorySyncResponse contract

```
HistorySyncResponse {
    requestID: UUID
    lastSyncAt: Date
    messages: [MessageSnapshot]
}
```

- Responses overwrite local storage only when `updatedAt` is newer; otherwise they are ignored.
- The new cursor is persisted immediately via `HistoryState.lastSyncAt`.

## Temp Messages & Replay

- Temp messages accumulate while history is syncing. They are not included in sync requests; instead, they flush through the messaging layer once history reports `.success`.
- After disconnect/reconnect, HistoryClient checks the “initial sync completed” flag. If set, it replays outstanding temp items by re-issuing `conversation.items.create`. Responses (`conversation.response.create`) remain the responsibility of the messaging layer.
- Replays are idempotent thanks to server-side handling keyed by `message_id`. HistoryClient does not add debouncing; the server guard is sufficient.
- When sync finishes successfully we enqueue `conversation.items.create` for every pending `TempMessage`, followed by the matching `response.create`. Failures leave the temp entry pending until the next attempt.
- Live websocket events (`conversation.item.*`, `conversation.updated`) promote temp rows to durable storage and delete the temp copies once the server confirms them.

## Disconnect & Reconnect

- History reacts purely to streamed session phases. The pipeline requests `resetState: true` in two situations:
  1. The active provider was removed or replaced (`providerA → nil` or `providerA → providerB`).
  2. The session transitions to `.disconnecting` with `SessionFailure.reason` of `.explicitReset` or `.selectionChanged`.
  Transient drops (`reason == .networkLost`) keep cursors intact; we simply wait for the session to reconnect.
- After any successful reconnect (`phase: .connected`), the pipeline issues a `resetState: false` sync so replay logic can flush temps again. Temp storage retains pending items until they are acknowledged via durable events, so reconnects behave like cold starts without connection identifiers.

## Outstanding Work / TODOs

- **Realtime ingestion parity** – ensure realtime history ingestion (e.g. responses arriving via websockets) continues to promote temp messages and aligns with the new command flow. Current implementation relies on storage observers; double-check once Stage D realtime work lands.
- **UI indicators** – history status badges/spinners are tracked in a separate task (`docs/tasks/history-sync-indicators.md`). The pipeline exposes enough state to drive that UI but the components are not yet updated.
- **Legacy doc cleanup** – remaining references in `docs/architecture.md` should be moved here or retired once the architecture directory is complete.

## References

- `docs/tasks/done/history-migration.md`
- `docs/tasks/done/history-durable-sync.md`
- `docs/tasks/done/history-replay-after-disconnect.md`

# History Pipeline Overview

This document summarizes the current history pipeline after the Stage B migration (November 2025). It distils the work captured in `docs/tasks/done/history-migration.md`, `history-durable-sync.md`, and `history-replay-after-disconnect.md`, focusing on the stable contracts we rely on today. Terminology (“server-backed”, “host runtime”, etc.) matches the definitions in `../glossary.md`.

## Goals & Constraints

- Durable chat history lives in app storage (SwiftData) and mirrors the provider’s source of truth.
- Each device is the single writer for its own SwiftData store. There is no iCloud/CloudKit replication; cross-device sync happens only via realtime commands.
- Temp messages exist only until the server acknowledges them; they never appear in sync requests.
- The server already deduplicates by `message_id`. Never add extra “just in case” filters on the client: if the user sends the same payload 20 times with the same id, the server will coalesce it. Always pick the path that favours the user experience, even if it adds redundant work for the local server process.
- The history pipeline must survive reconnects, provider switches, and offline resume without duplicating messages or losing cursor progress.
- UI code should treat the history layer as passive: it triggers sync and displays storage contents, but temp replay and durability guarantees live inside the history clients.

## Server-Backed Context

- The primary consumer of this pipeline is the iPhone client operating in server-backed mode. The phone connects (typically via Tailscale) to the user’s Mac, which runs `RealtimeServerRunner`.
- All history sync travels over that websocket connection. `RealtimeRoutes` deserialize `history.syncConversation` commands and call straight into the Mac’s `HistoryPipeline`; responses flow back over the same channel.
- Because the Mac is still the single writer for its storage, remote devices never manipulate that store directly. They rely on the realtime channel both for inference (see `inference.md`) and for history sync; temp promotion/durable writes all happen locally on the Mac before results are streamed back. iPhone clients keep their own SwiftData history/cursors locally, but that data never propagates back into the Mac except through the realtime pipeline. When someone chats directly on the Mac while the realtime server is running, those local writes still go to the Mac’s SwiftData store first and `HistoryPipeline`/`RealtimeRoutes` stream the resulting events to every connected client.
- While the server is running the local Mac UI still uses `LocalMessageFacet` directly, but the loopback guard prevents selecting the server-backed provider locally to avoid conflicting sessions.

## Key Components

- **HistoryClient / HistoryPipeline** – orchestrates sync, persistent cursor management, and temp replay. It communicates with the server via command events (`history.syncConversation`) and handles durable storage writes.
- **HistorySyncStateClient** – stores per-conversation cursors and flags such as “initial sync completed”.
- **CapabilitySessionsClient** – provides session state and lifecycle hooks for the history capability (Phase 1.5). For local providers, the history capability publishes `phase = .noop` so sync immediately resolves.
- **ServerBackedMessageFacet / LocalMessageFacet** – initiate message submissions once history is hydrated. They are responsible for enqueuing `conversation.items.create` (server-backed) or running local inference; history just guarantees the durable snapshot is ready.

## Sync Lifecycle

1. **Entry point** – `ChatConversationFeature` sets `historyPhase = .syncing` and calls `history.syncConversation(conversationID)` as soon as a conversation opens or reconnects.
2. **Capability check** – HistoryClient waits for `CapabilitySessionsClient` to report a usable history session. If the capability is absent or in `.noop`, the sync completes with status `.skipped`.
3. **Request build** – HistoryClient loads the durable diff since `HistorySyncState.lastSyncAt`, constructs a `HistorySyncRequest` containing only durable messages, and emits it over the command channel (`HistorySyncRequestEvent`). Temp messages are excluded.
4. **Response handling** – On `HistorySyncResponseEvent` HistoryClient batches updates into storage, applies the new cursor, and promotes any pending temp messages that match returned durable IDs (covers reconnects where `conversation.item.added` was missed). Durable writes happen atomically to avoid interleaving with UI mutations.
5. **Completion** – After persistence, HistoryClient marks the conversation’s initial sync flag as `true` (if this was the first successful sync) and returns `.success`. UI transitions `historyPhase` to `.idle`.
6. **Flush** – Once the phase is idle, `ChatConversationFeature` fetches pending temps from SwiftData and flushes them through the messaging layer (server-backed submits, local inference). There is no in-memory buffer.

## Temp Messages & Replay

- Temp messages accumulate in SwiftData while history is syncing. They are not included in sync requests; instead, they flush through the messaging layer once history reports `.success`.
- After disconnect/reconnect, HistoryClient checks the “initial sync completed” flag. If set, it replays outstanding temp items by re-issuing `conversation.items.create`. Responses (`conversation.response.create`) remain the responsibility of the messaging layer. Any temps already durably present in the sync response are promoted during response handling, so they don’t linger.
- Replays are idempotent thanks to server-side handling keyed by `message_id`. HistoryClient does not add debouncing; the server guard is sufficient.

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

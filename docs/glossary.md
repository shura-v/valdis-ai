# Glossary

Short definitions for the terms we use across the Stage D docs/code. Use these names in discussions and link back here when questions about runtime/storage modes pop up.

## Server-backed mode / Host runtime

- **Meaning.** Remote clients (usually iPhone) connect to a Mac-hosted realtime server and rely on the Mac to execute inference/history. Earlier docs and APIs still say “server-backed”; “host runtime” is the newer friendly label. The two are synonymous.
- **Execution.** Every command received over websocket (`conversation.items.*`, `history.sync.*`) is forwarded straight into the Mac’s `LocalMessageFacet`/`HistoryPipeline`. There is no separate remote provider. See `docs/architecture/inference.md` and `docs/architecture/history.md` for the full flow.
- **Storage.** The Mac remains the single writer of its own SwiftData store. Remote clients keep their own SwiftData caches/cursors, but anything that needs to land durably on the Mac goes through realtime.

## Local runtime

- Runs entirely on the device where the UI is active (e.g. chatting directly on the Mac without remote clients).
- Uses the same SwiftData store as the host runtime; the realtime server (when enabled) simply mirrors those local writes to connected clients so their caches stay aligned.

## Single-writer storage

- Each device writes only to its own SwiftData store. There is no CloudKit/iCloud replication of chat content.
- Mac storage is written by Mac processes only; iPhone storage is written by iPhone processes only. Cross-device sync happens strictly through realtime commands/events.
- The history cursor discipline still applies: advance cursors only on confirmed server events (`HistoryPipeline` is authoritative).

## Realtime server / RealtimeRoutes

- `RealtimeServerRunner` hosts websocket routes (`RealtimeRoutes`) on the Mac. It bridges remote commands into local services and broadcasts local mutations back to clients.
- Routes are stateless; they depend on `CapabilitySessionsClient` leases instead of owning providers themselves.


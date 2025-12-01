# Glossary

Short definitions for the terms we use across the Stage D docs/code. Use these names in discussions and link back here when questions about runtime/storage modes pop up.

## Server-backed mode / Host runtime

- **Meaning.** Remote clients (almost always the iPhone app) connect to a Mac-hosted realtime server and rely on the Mac to execute inference/history. Earlier docs and APIs still say “server-backed”; “host runtime” is the newer friendly label. The two are synonymous.
- **Execution.** Every command received over websocket (`conversation.items.*`, `history.sync.*`) is forwarded straight into the Mac’s `LocalMessageFacet`/`HistoryPipeline`. There is no separate remote provider. See `docs/architecture/inference.md` and `docs/architecture/history.md` for the full flow.
- **Storage.** The Mac remains the single writer of its own SwiftData store. Remote clients keep their own SwiftData caches/cursors, but anything that needs to land durably on the Mac goes through realtime.
- **Typical usage.** 99 % случаев — iPhone клиент управляет Mac. Планируя UX/трейд-оффы, исходите из того, что UI и `ServerBackedMessageFacet` живут в iOS-приложении, а inference и rename/история выполняются на Mac.

### ServerBackedMessageFacet (client-side)

- **What it is.** A TCA dependency used on the **client** (Mac UI or iPhone UI) to submit messages via the realtime connection. Название отражает то, что он работает с сервер-backed провайдерами, но исполняется внутри клиентского приложения, а не на самом хосте.
- **Responsibilities.** Queues conversation operations, prepares `LlmInferenceRequest`/`resume` payloads, and observes inference results to keep local temp history in sync with the realtime stream.
- **Non-responsibilities.** It does **not** live on the realtime server and does not process websocket traffic. Server-side promotion/rename/history logic still runs in `RealtimeRoutes` and storage repositories.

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

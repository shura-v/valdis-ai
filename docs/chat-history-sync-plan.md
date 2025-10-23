# Chat History Synchronization Plan

This document outlines the follow-up work required to migrate the chat history pipeline away from the global `seq` counter and toward timestamp-first ordering with a device-local sync cursor. The migration removes the need for resequencing logic while preserving deterministic ordering between user and assistant messages.

> For how these responsibilities slot into the upcoming session stack, see the
> parallel rollout plan in [`docs/session-migration-plan.md`](session-migration-plan.md).

## Goals

- Replace `seq`-driven ordering with timestamp-based sorts: conversations order by `updatedAt` descending while individual messages order by `createdAt` ascending, retaining `seq ∈ {0,1}` as a tie breaker for messages that share the same creation timestamp.
- Persist a device-specific `lastSyncTimestamp` outside of SwiftData so offline edits do not advance the remote sync cursor.
- Eliminate resequencing and gap-repair code paths that previously handled out-of-order `seq` values.

## Key Decisions

1. **Conversation and message ordering**
   - Persist `seq` strictly as `0` for user messages and `1` for assistant messages.
   - Sort conversations by `updatedAt` descending so the most recently active thread surfaces first without resorting edited messages.
   - Sort fetch descriptors and UI collections for messages by `createdAt` ascending, then by `seq`, ensuring edited messages stay anchored to their original position while still using `seq` as a deterministic tie breaker.
   - Ensure `updatedAt` is refreshed on every edit so SwiftData reflects the most recent mutation for conversation recency.

2. **Sync cursor storage**
   - Introduce a single JSON payload under `Application Support/sync/state.json` with the shape `{ "version": <Int>, "sync": { "conversations": { <conversation-id>: { "lastSyncTimestamp": <ISO8601 string>, "lastMessageID": <String> } } } }`.
   - Track each conversation's cursor inside the shared `conversations` map so all device-local sync metadata lives in one file.
   - Advance the cursor using the lexicographically greatest `(updatedAt, messageID)` pair from the response so ties on `updatedAt` cannot drop later inserts that reuse the same timestamp.
   - Update the JSON file only after successful server syncs; never mutate it in response to offline edits.

3. **Repository and service adjustments**
   - Remove `nextSequence`, resequencing, and gap-detection helpers from `MessageRepo`.
   - When inserting messages, derive `seq` from the role (`.user` → `0`, `.assistant` → `1`).
   - Update `ChatConversationFeature` to request history using the persisted `lastSyncTimestamp` cursor and to refresh `updatedAt` timestamps on local edits.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L220-L486】

4. **Server contract review**
   - Audit endpoints that currently expect `since_seq` and introduce `since_timestamp` or equivalent.
   - Confirm that server responses are sorted by `updatedAt` and include the authoritative timestamp values.
   - Emit a consistent payload shape for every mutation: each record arrives with a fresh `updatedAt` and an `isDeleted` flag (`true` only when the row should be soft-deleted).
   - Treat remote mutations as upserts on the client—update payload fields, preserve the original `createdAt`, and keep `seq` derived from the role (`0` for user, `1` for assistant).
   - Define migration steps so both cursors can coexist during rollout, preventing clients that still use `seq` from regressing.

## Work Breakdown

1. **Data model adjustments**
   - Clamp all message creation/update paths to write `seq` as `0` or `1`.
   - Introduce an `isDeleted` flag on `Conversation` and `Message`, defaulting to `false`, so soft deletions flow consistently through sync.
   - Add tests that verify sorting stability when multiple messages share the same `updatedAt`.

2. **Persistence layer**
   - Refactor `MessageRepo` fetch descriptors to order by `createdAt`, then `seq`.
   - Delete resequencing logic and related unit tests.
   - Ensure history export/import paths no longer assume globally increasing `seq` values.

3. **Sync cursor persistence**
   - Implement a helper that loads and saves the shared JSON cursor file, exposing typed accessors for both `lastSyncTimestamp` and `lastMessageID` stored under `sync.conversations[conversationId]`.
   - Integrate the helper into `ChatConversationFeature` so it updates individual conversation entries only after syncing remote changes.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L466-L505】
   - Handle missing files or absent conversation keys by treating the cursor as `(Date.distantPast, messageID: nil)` and creating the JSON structure on demand.

4. **Service and networking updates**
   - Update history-fetch requests to send both `lastSyncTimestamp` and `lastMessageID` (or equivalent secondary key) so the server can resume from an exact `(timestamp, id)` cursor.
   - Translate server responses into local updates, refreshing `updatedAt` and writing the new cursor on success.
   - When receiving messages, deduplicate items whose `(updatedAt, id)` precedes or matches the stored cursor to protect against duplicate deliveries.
   - Remove `seq` parameters from WebSocket subscriptions once the server accepts timestamp-based cursors.

5. **Migration and rollout**
   - Ship a phased migration that writes both `seq` and `updatedAt` for compatibility.
   - Provide tooling to backfill `updatedAt` for legacy rows if necessary.
   - Monitor sync logs to ensure devices converge after the new cursor rolls out.

6. **User interface affordances**
   - Add a `Sync` entry to the chat setup flow (`SetupStep.sync`) so advanced sync actions are discoverable.
   - Expose a "Clear sync state" button within the new step that deletes the shared JSON cursor file, forcing a full resync on next launch.

## Open Questions

- Should we version the JSON cursor file structure to support future metadata?
  - **Answer:** Yes. Add a top-level `version` field so we can extend the payload without breaking existing readers. Increment the version whenever the schema changes and gate new fields by version checks.
- Do we need a conflict-resolution policy when two devices edit the same message before syncing?
  - **Answer:** Apply "latest `updatedAt` wins" semantics. On sync, keep the message payload whose `updatedAt` is most recent, ensuring deterministic convergence without extra merge UI.
- What telemetry is required to detect stalled cursors or repeated sync failures?
  - **Answer:** Implement a minimal telemetry set: emit local events `sync_start`, `sync_success`, `sync_failure`, and `cursor_advanced`; track in-memory counters `lastSuccessAt`, `consecutiveFailures`, and `timeSinceLastSuccess`; trigger warnings when `consecutiveFailures ≥ 3` or `timeSinceLastSuccess > 30m`; persist the logs to `os_log(category: "sync")` and optionally append to `Application Support/Valdis/logs/sync.log`.

## Integration with the v2 session stack

- **HistoryProvider** – Implement the sync logic as a dependency injected into
  features. The default `ServerBackedHistoryProvider` consumes events from the
  new v2 sessions, performs `hydrate(since:)` backfills, and yields a single
  `AsyncStream<HistorySyncEvent>`. `LocalHistoryProvider` mirrors the same API
  for profiles without a remote server.
- **HistorySyncStateClient** – Store `(lastSyncTimestamp, lastMessageID)` in
  `Application Support/sync/state.json` via an actor that lives alongside other
  v2 clients. It never touches SwiftData, preserving the single-writer boundary.
- **Conversation authority** – When `ProviderDescriptor.conversationAuthority`
  is `.server` (today that maps to `providerKind == .serverBacked`), LLM sessions
  call into an `LlmConversationsFacet` so create/delete commands reach the
  backend before history sync promotes temps. `.client` providers skip the facet
  and rely entirely on local temp promotion. Either way the history provider
  stays the source of truth that actually writes `Conversation` records.
- **Attach sequence** – `ChatShellFeature` reads the cursor, hydrates via the
  provider, subscribes to its stream with `CancelID.history`, and only then sends
  new commands. Server-driven events advance the cursor; local edits leave it
  untouched.
- **Cursor propagation** – REST calls and websocket handshakes include the cursor
  pair. Providers deduplicate inbound updates by `(updatedAt, id)` before
  forwarding mutations to `WorkflowStorageClient`.
- **Temp promotion** – Providers promote `TempConversation` / `TempMessage`
  records using the shared storage client so IDs remain stable and UI merges via
  `@Query` stay flicker-free.


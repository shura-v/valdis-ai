## Capability router chunking

Goal: move chunking logic entirely into the server-backed capability router on the client side and the host runtime routes, leaving UI reducers/history/chat features identical to `main`. Only two files (plus any tiny helpers in those components) should change; everything else must remain untouched or reverted.

### Scope

1. **Client capability chunker** – Update `ServerBackedLlmCapability` (and its immediate helpers/extensions) so that outbound `history.sync.request`/`conversation.list.request` payloads are chunked per provider limit before crossing the realtime transport. It is OK to place the chunking helpers in a dedicated `ServerBackedLlmCapability+Chunking.swift`, but only that capability may consume them.
2. **Host runtime chunker** – Update `RealtimeRoutes` (or the equivalent host route handler) to accept chunked request frames, reassemble them, and deliver full payloads to local services; continue chunking responses as needed. Likewise, chunking helpers can live in a `RealtimeRoutes+Chunking.swift` extension as long as they are not reused elsewhere.

### Constraints

- No changes to reducers/UI/state machines beyond reverting them to `main`. HistoryClient, ChatListFeature, etc., must not know about chunking or payload limits.
- Only the two chunker locations (client capability, host routes) may be modified; any additional helpers must live alongside those files.
- Continue using the single default payload limit from `ProviderDefaults`; provider params can still store overrides, but non-chunker code should not reference them.
- We do **not** support pre-existing server-backed installs for this work; assume a clean setup with no legacy providers to migrate.

### Steps

1. ✅ Revert HistoryClient/ChatList/related UI code to `main` behavior if not already done. - DONE
2. Implement client capability chunker:
   - Read provider limit from params.
   - Split outbound history/list payloads into <= limit frames, adding metadata for reassembly.
   - Ensure UI still receives full responses only (no chunk awareness).
3. Implement host runtime chunk handling in `RealtimeRoutes`:
   - Accept chunked request frames, reassemble before dispatching to storage/history.
   - Keep existing response chunking intact and symmetrical.
4. Add focused tests covering the new chunkers (client + host) without touching UI tests.
5. Document completion in the realtime-chunking task when done.

### Acceptance

- Only `ServerBackedLlmCapability` (client) and `RealtimeRoutes` (host) contain chunking logic.
- UI/history/chat codepaths match `main` (no payload limit handling).
- Tests for both chunkers pass; existing suites remain green.

## Connection ID Simplification Plan

We want to delete `connectionId` from the client-side session model, but it is
woven through the entire capability stack. Dropping it requires an incremental
plan so we do not break realtime/session management in one shot.

### Current footprint
- `SessionState`, `SessionLeaseToken`, `DisconnectHookToken`,
  `CapabilitySessionDisconnectContext`.
- All session extensions (`CapabilitySessionRegistry+LLM/STT/TTS`) and the core
  registry (`handleTransportEvent`, teardown, periodic probes, etc.).
- Client façades (`CapabilitySessionsClient`, `InferenceSessionsClient`,
  `SetupSessionsClient+STT/TTS`), plus feature code that watches
  `connectionId` changes (`RealtimeObserverFeature`, `HistoryPipeline`,
  `LocalMessageFacet`, `ServerBackedMessageFacet`, setup flows).
- Tests and docs that expect the connection marker (chat, history, capability
  registry, inference).

Because the server runtime still tracks actual websocket IDs for routing,
removing the client-side connection markers must be done carefully and staged.

### Proposed stages
1. **Registry/Core update**
   - Remove `connectionId` fields from `SessionState`, lease tokens, and
     disconnect hooks.
   - Simplify `CapabilitySessionRegistry` and `CapabilitySessionStateRegistry`
     (no pending rehandshake, no connection-scoped hooks/barriers).
   - Adjust `CapabilitySessionsClient` / `InferenceSessionsClient` APIs so they
     no longer expose `connectionId`.
   - Update LLM/STT/TTS extensions and unit tests.

2. **Feature & client migration**
   - Update `RealtimeObserverFeature`, `HistoryPipeline`, `LocalMessageFacet`,
     `ServerBackedMessageFacet`, setup flows, etc., so they rely on explicit
     state transitions or restart signals instead of `connectionId` diffs.
   - Refresh the corresponding tests (chat, history, inference, setup).

3. **Docs & cleanup**
   - Update architecture/inference docs and changelog to describe the new model.
   - Remove any residual references to connection generations, keeping only the
     actual websocket IDs inside the server runtime where they are still needed.

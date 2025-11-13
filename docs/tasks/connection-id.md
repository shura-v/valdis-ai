## Connection ID Simplification Plan

We want to delete `connectionId` from the client-side session model, but it is
woven through the entire capability stack. Dropping it requires an incremental
plan so we do not break realtime/session management in one shot.

### Current footprint
- `SessionState`, `DisconnectHookToken`,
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

    •    We enforce a strict lifecycle: connection A closing -> A closed -> only then B starts. There are no overlapping generations.
    •    We are intentionally dropping the extra protection against late events: if something arrives after A is closed, that’s a teardown bug we want to fix, not mask with an ID.
    •    Remove connectionId from SessionState, lease tokens, hooks and all guards. Do not introduce any replacement like generationId/epoch/etc.
    •    UI should rely on explicit state transitions.
    •    Final goal: a single active session, a single transport, no generations, no lease mechanics. Occasional visible errors on reconnect are acceptable because we always resync history on a fresh connection.
    
- [x] **Stage 1 – Registry/Core update**
  - [x] Remove `connectionId` fields from `SessionState`, lease tokens, and
    disconnect hooks.
  - [x] Simplify `CapabilitySessionRegistry` and `CapabilitySessionStateRegistry`
    (no pending rehandshake, no connection-scoped hooks/barriers).
  - [x] Adjust `CapabilitySessionsClient` / `InferenceSessionsClient` APIs so they
    no longer expose `connectionId`.
  - [x] Update LLM/STT/TTS extensions and unit tests.

- [x] **Stage 2 – Feature & client migration**
  - [x] Update `RealtimeObserverFeature`, `HistoryPipeline`, `LocalMessageFacet`,
    `ServerBackedMessageFacet`, setup flows, etc., so they rely on explicit
    state transitions or restart signals instead of `connectionId` diffs.
  - [x] Refresh the corresponding tests (chat, history, inference, setup).

- [x] **Stage 3 – Docs & cleanup**
  - [x] Update architecture/inference docs and changelog to describe the new model.
  - [x] Remove any residual references to connection generations, keeping only the
    actual websocket IDs inside the server runtime where they are still needed.
  - [x] Remove the `add/removeBeforeDisconnectHook` API. History reset, local/server facet cleanup, and chat cancellations now hang off explicit `SessionState` transitions; websocket drops simply surface an error to the UI instead of fanning cancellations through a hook registry.

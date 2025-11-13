# Cancel-Active Mechanics (Current State)

_Updated: 2025-11-13_

This note explains when we actually cancel in-flight LLM responses today, which
call sites invoke `ChatClient.cancelActive`, and how `connectionId` is (or is not)
carried through the stack after the connection-id cleanup.

## Local LLM submissions

- Local inference runs entirely inside `LocalMessageFacet`
  (`Valdis/Core/v2/Conversations/Facets/LocalMessageFacet.swift`).  
- `LocalMessageFacet.ingest` calls `cancelActiveInferenceIfNeeded` **only** when a
  new user message arrives for the same conversation (`lines ~180-210`).  
- That helper now invokes `InferenceSessionsClient.cancelInference` so the
  provider actually stops streaming, and it keeps the `activeInferences` entry
  until the cancellation succeeds. While the RPC is in flight we block nothing —
  ingest continues immediately — but the bookkeeping stays intact in case the
  provider reports an error.  
- Practical effect: the latest user message always wins, but disconnects simply
  surface an error and we rely on history sync to reconcile once the transport
  returns.

## Server-backed submissions

- Client-side reducers call `serverBackedMessageFacet.submit` via
  `ServerBackedMessageFacetClient` (`Valdis/Core/Dependencies/ServerBackedMessageFacetClient.swift`).  
- `ServerBackedMessageSubmitRequest` no longer carries `currentConnectionID`.
  We removed the tracking dictionaries inside `ServerBackedMessageFacet`, so
  there is no per-connection bookkeeping left.  
- Because of that change, `ServerBackedMessageFacet` no longer calls
  `chatClient.cancelActive` automatically when a websocket disconnects or when
  the session transitions. Provider-side cancellation is, again, purely
  user-driven (a new submission replaces the previous run). The facet still
  emits state changes when completions/failures arrive, but it does not attempt
  to stop remote work on teardown.

## `connectionId` status

- `SessionState` and the capability clients no longer expose `connectionId`.  
- The remaining usages are:
  - Realtime infrastructure (`RealtimeRoutes`, `ClientHub`) keeps the websocket
    UUID locally for logging and dup-detection.  
  - `ChatClient` still records `connectionID` inside its coordinator (it powers
    `cancelActive(conversationID:nil, connectionId)`), but nothing outside
    realtime passes a non-`nil` value anymore.  
- Until we reintroduce a UX that needs per-connection cancellation, `connectionId`
  is strictly a transport-layer concern and no longer flows through capability or
  facet APIs.

## Summary

- **Only user-driven actions cancel work** (new message replaces the old run).  
- **Disconnects and provider resets just clear bookkeeping**; we do not issue
  cancellation RPCs automatically anymore.  
- **`connectionId` lives purely at the transport boundary** (websocket ID,
  optional submit metadata). It no longer participates in capability/session
  APIs after the Stage 3 cleanup.

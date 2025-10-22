# v2 migration — Phase 2 checklist

> Goal: expose domain-specific session events while keeping transports hidden.

- [x] Define `LlmSessionEvent` with connection, error, model list, and response
  cases mapping one-to-one with `ServerBackedSessionEvent` payloads.
- [x] Provide an async stream adapter that converts `ServerBackedSessionEvent`
  sequences into `LlmSessionEvent` sequences for reducers.
- [x] Update `V2LlmSessionClient` to surface `AsyncStream<LlmSessionEvent>`.
- [x] Add placeholder enums for `SttSessionEvent` and `TtsSessionEvent` so phase
  3 sessions have typed signatures ready.
- [x] Extend unit tests to cover the mapping layer.
- [ ] Wire real transports into the adapter (phase 3).

# Next-generation session migration plan

> **Scope**: Build the new provider/session stack alongside the existing UI.
> The first phase focuses on carving out the core concurrency primitives,
> codecs, and domain events without touching SwiftUI features. Once the
> pipeline runs end-to-end, we will gradually migrate the UI to the new
> dependencies.

## Guiding principles

- Keep the current reducers, stores, and views intact while we prototype the
  parallel stack. No UI modules should depend on experimental APIs until the
  new flow is validated.
- Favour strongly typed, `Sendable`-safe events across every boundary. Domain
  reducers must never downcast payloads or deal with untyped envelopes.
- Centralise serialization logic so transports (REST, `webSocket`, `local`)
  and sessions can share codecs without leaking JSON glue into TCA domains.
- Continue using `WorkflowStorageClient` as the single writer. The `Workflow*`
  prefix reflects the legacy storage/session surface we already ship; during
  the migration, those clients remain the sole code paths that persist or
  promote records.
- House every new parallel implementation type under a dedicated `v2`
  namespace (e.g. `Valdis/Core/v2/...`) so legacy and experimental stacks stay
  decoupled while we iterate.

## Phase 1 — Transport-agnostic event layer

1. **Define server envelopes**
   - Introduce `ServerBackedKind` (`String`-backed, `Codable`, `Equatable`,
     `Sendable`) to enumerate payload families.
   - Add `ServerBackedEnvelope { kind: ServerBackedKind, payload: Data }`,
     conforming to `Codable`, `Equatable`, and `Sendable`.
   - Replace `RealtimeEvent` glue with `ServerBackedEvent` value types that
     represent concrete server messages (e.g. `ProviderModelListResponseEvent`,
     `WorkflowSessionErrorEvent`). Eliminate `toJSON` / `fromJSON` utilities.

2. **Implement `ServerBackedCodec`**
   - Provide bidirectional transforms between envelopes and strongly typed
     `ServerBackedEvent` enums.
   - Ensure the codec tolerates unknown kinds (surface as `.unknown(kind: String)`)
     so we can log and drop unsupported payloads without crashing sessions.

3. **Session-facing event sums**
   - Introduce `ServerBackedSessionEvent: Equatable & Sendable` to aggregate
     decoded server events plus session lifecycle signals (`connected`,
     `disconnected`, `error`).
   - Update WebSocket session prototypes to surface
     `AsyncStream<ServerBackedSessionEvent>` from their `events()` API.

> Tracking task: [`docs/tasks/v2-phase1.md`](tasks/v2-phase1.md) captures the
> concrete checklist for this phase and will be updated as deliverables land.

## Phase 2 — Domain event facades

> Tracking task: [`docs/tasks/v2-phase2.md`](tasks/v2-phase2.md) captures the
> concrete checklist for this phase and is updated as work lands.

1. **LLM session contract**
   - Model `LlmSessionEvent: Equatable, Sendable` with explicit cases for
     connection status, errors, provider model responses, and each LLM payload
     (`message.created`, `response.created`, `response.completed`,
     `response.failed`, `response.cancelled`, plus `.unknown`).
   - Provide an adapter from `AsyncStream<ServerBackedSessionEvent>` to
     `AsyncStream<LlmSessionEvent>` so reducers never downcast envelopes.
   - Guarantee the canonical event order: `message.created → response.created →
     response.completed | response.failed | response.cancelled` and keep
     optimistic persistence (temps + promotions) driven by session events.

2. **STT/TTS placeholders**
   - Introduce `SttSessionEvent` and `TtsSessionEvent` enums that at least expose
     connection and error cases, leaving room for transcription/synthesis payloads.
   - Document the eventual payload needs alongside the LLM facade so transports
     can reuse the codec infrastructure when those events materialise.

## Phase 3 — Parallel session stack

1. **Session registry prototype**
   - Build `SessionRegistry` actor keyed by
     `(capability, providerID, baseURL, connectionType)`.
   - Maintain reference counts and perform teardown once the last subscriber
     releases a session.

2. **Capability sessions**
   - Stand up `LlmSession`, `SttSession`, and `TtsSession` actors that accept
     a `ProviderDescriptor` and lazily acquire transports via a factory.
   - Encapsulate reconnection logic per `connectionType`:
     - `webSocket`: persistent link with liveness pings and backoff.
     - `rest`: stateless requests with idempotent retries only.
     - `local`: immediate execution with process-scoped errors only.

   > **How Phase 3 relates to existing providers**: the first increment keeps the
   > legacy providers (`ServerBackedProvider`, `OllamaProvider`,
   > `AppleTTSProvider`, `WhisperProvider`) untouched. Instead we introduce thin
   > v2 adapters that depend on the same *interfaces* those actors already use
   > (model listing, inference APIs, etc.). The adapters live under
   > `Valdis/Core/v2/...` and are resolved through new dependency clients so the
   > registry can spin them up without touching the legacy DI graph. This lets us
   > reuse the production-ready transport glue while proving the new lifecycle
   > logic. Once the adapters exercise the entire flow we can decide whether to
   > retire the legacy actors or keep them as fallbacks.

3. **Transport adapters**
   - Implement `WebSocketConnection`, `RestConnection`, and `LocalExecutor`
     protocols that expose unified APIs (`send`, `events`, `cancel`).
   - Ensure WebSocket codec integration happens entirely inside the transport
     layer so sessions observe `ServerBackedSessionEvent` only.

## Phase 4 — Storage alignment

1. **Temp entities**
   - Add `TempConversation` alongside `TempMessage` in the local SwiftData
     configuration. Both entities should share the same `id` as their durable
     counterpart when promoted.
   - Extend `WorkflowStorageClient` with helpers to create, promote, and delete
     temp records transactionally.

2. **@Query rendering guide**
   - Document the merge flow in `docs/architecture.md`: run two `@Query`
     requests (durable + temp), deduplicate by ULID/UUIDv7, and sort by
     `(createdAt, id)` before rendering.

## Phase 4b — History synchronisation hookup

> Detailed cursor semantics and ordering live in
> [`docs/chat-history-sync-plan.md`](chat-history-sync-plan.md). This phase wires
> those rules into the new session stack without regressing the legacy UI.

1. **Introduce a dedicated provider**
   - Add `v2/HistoryProvider` protocols plus `ServerBackedHistoryProvider` and
     `LocalHistoryProvider` implementations. Both expose
     `hydrate(since:) -> [HistorySyncEvent]` and `events() -> AsyncStream<HistorySyncEvent>`.
   - Keep transports hidden behind the provider; it consumes session events and
     translates them into storage edits via `WorkflowStorageClient`.

2. **Persist sync cursors outside SwiftData**
   - Implement `HistorySyncStateClient` (an actor under `v2` dependencies) that
     stores `{ lastSyncTimestamp, lastMessageID }` in
     `Application Support/sync/state.json`.
   - Expose load/save APIs so reducers can read the cursor before attach and
     advance it only after confirmed server updates.

3. **Attach before sending commands**
   - Update the `ChatShell` prototype to read the cursor, call
     `HistoryProvider.hydrate(since:)`, and subscribe with `CancelID.history`
     before issuing new session commands.
   - Ensure cursor advancement happens exclusively on server-driven events; local
     edits leave the JSON untouched.

4. **Align ordering and promotion**
   - Keep conversation ordering by `updatedAt` descending and messages by
     `(createdAt ascending, seq)` when hydrating.
   - Promote `TempConversation` / `TempMessage` records with matching IDs inside
     a single storage transaction, deleting the temp rows immediately after the
     durable write.

5. **Cover transport nuances**
   - Pass `(sinceTimestamp, lastMessageID)` pairs to REST requests and websocket
     handshakes.
   - Deduplicate inbound history by `(updatedAt, id)` before writing; local-only
     providers echo existing data without moving the cursor.

6. **Testability**
   - Reducer tests assert the attach order, `CancelID.history` cancellation, and
     cursor advancement rules.
   - Integration tests for `HistoryProvider` + `WorkflowStorageClient` validate
     deduplication, promotion, and merged `@Query` rendering.

## Phase 5 — Feature migration (deferred)

1. Wire new dependency clients (`llm`, `stt`, `tts`) to resolve sessions through
   the registry while keeping existing reducers untouched.
2. Provide feature-specific facades that map `LlmSessionEvent` streams to
   reducer actions. Only after the new sessions are feature-complete do we
   retire the legacy runtime-backed clients.

## Acceptance checklist

- [ ] WebSocket prototype streams `ServerBackedSessionEvent` via async sequences.
- [ ] LLM reducers observe the new event enum without referencing legacy DTOs.
- [ ] Storage promotions keep temp IDs identical to durable records.
- [ ] UI renders messages via `@Query` merge (no arrays cached in TCA stores).
- [ ] Existing UI continues to compile and run against legacy clients until the
      migration toggles over to the new stack.


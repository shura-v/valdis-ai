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
  prefix reflects the v1 storage/session surface we already ship; during
  the migration, those clients remain the sole code paths that persist or
  promote records.
- House every new parallel implementation type under a dedicated `v2`
  namespace (e.g. `Valdis/Core/v2/...`) so existing and experimental stacks stay
  decoupled while we iterate.
- **ID semantics (client-generated)**
  - Conversations, messages, and temp entities always originate from
    client-generated identifiers owned and assigned by the app.
  - Servers validate and echo identifiers without ever re-keying records.
  - Commands and events are idempotent by identifier; repeated delivery must be
    safe.
  - Promotions from temp to durable storage preserve the original identifier
    byte-for-byte.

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

> Tracking task: [`docs/tasks/v2-phase3.md`](tasks/v2-phase3.md) captures the
> concrete checklist for this phase and will evolve alongside the rollout.

> **Phase 3 completion summary**
>
> - ✅ Conversation authority surface implemented in
>   `Valdis/Core/v2/Conversations/ConversationAuthority.swift` with focused
>   coverage in `ValdisTests/v2/ConversationAuthorityTests.swift`.
> - ✅ Provider descriptor routing exposes
>   `conversationAuthority` (see
>   `Valdis/Core/v2/Providers/ProviderDescriptor.swift`)
>   and is covered by `ValdisTests/v2/ProviderDescriptorConversationAuthorityTests.swift`.
> - ✅ Server-backed queue lifecycle and rename replay exercised by
>   `ValdisTests/v2/LlmSessionServerBackedQueueTests.swift`, confirming the
>   `attach → hydrate → flush` contract and warn-level logging on retry
>   exhaustion.
> - ✅ Transport routing and provisioning helpers validated in
>   `ValdisTests/v2/Transports/TransportFactoryTests.swift` and
>   `ValdisTests/v2/Capabilities/ModelProvisioningRouterTests.swift`, ensuring
>   `.unsupportedCombination` handling stays observable.
> - ✅ Dependency wiring (`Valdis/Core/v2/Dependencies/LlmSessionDependencies.swift`)
>   registers the new session stack while remaining opt-in for production
>   features.

> **Mini pre-flight (run before touching code)**
>
> 1. Confirm `SessionKey` exists as its own type with unit coverage for hashing
>    and equality semantics.
> 2. Ensure `ProviderError.unsupportedCombination(StorageKind, ConnectionType)`
>    is defined and logged at warn level so unsupported pairings are visible
>    during development.
> 3. Double-check the session stream contract: a single terminal `.error`
>    followed by `finish()`, `AsyncStream` configured with a
>    `bufferingPolicy: .bufferingOldest(…)`, and cancellation wired through
>    `CancelID` helpers.

> **Go / No-Go gate**
>
> - ✅ Go once the registry skeleton, `LlmSession` scaffolding, `StorageKind` /
>   `providerKind` routers, and the server-backed conversation facet are ready.
> - 🚫 No-Go only if public payloads/enums lose their `Sendable` / `Equatable`
>   guarantees—fix those before proceeding.

> **Marching order**
>
> 1. Implement `SessionRegistry` and its tests (reference counting, teardown,
>    `SessionKey` stability).
> 2. Define capability protocols plus the small routing switches.
> 3. Bring up `LlmSession` with `AsyncStream<LlmSessionEvent>` honouring the
>    termination contract above.

1. **Session registry prototype** (✅ implemented in `Valdis/Core/v2/Sessions/SessionRegistry.swift`)
   - Build `SessionRegistry` actor keyed by
     `(capability, providerID, baseURL, connectionType)`.
   - Maintain reference counts and perform teardown once the last subscriber
     releases a session.
   - Introduce a dedicated `SessionKey` struct for the lookup tuple and cover its
     hashing/equality behaviour with unit tests.
   - Ensure cancelling with the same `CancelID` tears down the previous
     subscription without leaking streams.

2. **Design first-class capability interfaces** (✅ implemented in
   `Valdis/Core/v2/Capabilities`)
   - Define Swift protocols under `Valdis/Core/v2/...` for each capability
    (LLM, STT, TTS). They describe the full API surface we want—not the v1
    ones—including typed requests where necessary, strongly typed event streams,
    and `StorageKind`-aware helpers (`downloadModel`, `ensureModelAvailable`,
    `pullModel`). Each inference-style command accepts the same parameter
    objects used by selection UIs (`LLMParams?`, `STTParams?`, `TTSParams?`) so
    reducers never juggle ad-hoc metadata dictionaries. The STT surface stays
    intentionally lean for the initial WhisperKit rollout: it exposes
    `SttTranscriptionRequest` plus idempotent `startTranscribe` /
    `endTranscribe` commands keyed by client-generated IDs.
   - Keep the protocols free of v1 DTOs. They work directly with the new
     event enums and codec payloads so reducers never bridge back to `Realtime`
     types.
   - Centralise routing in a single adapter-level `switch` per capability: the
     storage helpers fan out on `StorageKind`, lifecycle helpers fan out on
     `ConnectionType`. Unknown permutations throw
     `.unsupportedCombination(StorageKind, ConnectionType)` so the compiler (and
     tests) enforce exhaustiveness. Log these errors at warn level so unsupported
     combinations surface during QA. The shared `ModelProvisioningRouter`
     provides this `switch`, records warn-level logs, and keeps the stream shape
     consistent via `ProvisionEvent`.
   - Keep capability protocols modular via optional facets (`ModelProvisioning`,
     `LlmConversationsFacet`, etc.) resolved by factories instead of using
     downcasts in reducers.
   - Require exposed payloads and enums to conform to `Sendable & Equatable`,
     reserving `@MainActor` for view-facing adapters only.

3. **Session actors built on the new interfaces**
   - Implement `LlmSession`, `SttSession`, and `TtsSession` actors that depend on
     the capability protocols above. Each session asks a factory for the correct
     capability implementation given a `ProviderDescriptor`.
   - Encapsulate reconnection logic per `connectionType`:
     - `webSocket`: persistent link with liveness pings and aggressive reconnect
       (fixed `0.1s`, no exponential backoff or jitter).
     - `rest`: stateless requests with idempotent retries only.
     - `local`: immediate execution with process-scoped errors only.
   - Accept a `SessionPolicy` (timeouts, backoff, keep-alive) from the session
     factory so features stay branch-free.
   - Standardise stream behaviour: configure `AsyncStream` with a dropping-oldest
     buffer, emit one terminal `.error` before finishing on cancellation or
     unrecoverable failure, and expose deterministic teardown points for tests.
   - Respond to system triggers so suspended sessions recover quickly:
     - **iOS**: on `scenePhase == .active` or `NWPathMonitor.status == .satisfied`
       enqueue a reconnect pipeline for `.serverBacked` providers that runs
       `attach → hydrate → flushQueue()`.
     - **macOS**: on `NSWorkspace.didWakeNotification` or
       `NWPathMonitor.status == .satisfied` kick off the same reconnect
       pipeline.

4. **Conversation authority and facets** (✅ implemented in v2 sessions)
   - **Descriptor surface**
     - Extend `ProviderDescriptor` (in `Valdis/Core/v2/Providers/ProviderDescriptor.swift`)
       with a computed `conversationAuthority` that surfaces the routing
       decision (`.server` when `providerKind == .serverBacked`, `.client`
       otherwise). Document this via `///` comments and back the behaviour with
       focused unit tests (`ProviderDescriptorConversationAuthorityTests`).
   - **Authority model**
     - Define `ConversationAuthority: Equatable & Sendable` under
       `Valdis/Core/v2/Conversations`. Provide helpers such as `isServerBacked`
       and `requiresQueueing` used by adapters and tests. Include a dedicated
       test suite covering each helper and default case.
   - **Facet contract**
      - Introduce `LlmConversationsFacet` with `createConversation(id:title:)`,
        `editConversation(id:title:)`, and `deleteConversation(id:)`. Server-backed
        providers vend concrete implementations; client-led providers return a
        `NoopConversationsFacet` that satisfies the protocol but emits debug-level
        logs when invoked. The protocol doc comment reiterates that message
        creation must reuse the client-supplied `message.id` so offline replays
        stay deterministic when transports echo acknowledgements.
    - **Queueing + lifecycle**
      - Model queued work via `ConversationOp: Equatable & Sendable` with
        `.create(id:title:)`, `.edit(id:title:)`, and `.delete(id:)`. Session actors host a FIFO queue
        guarded by `AsyncStream` back-pressure to replay pending operations
        deterministically during reconnects. The FIFO queue is in-memory only;
        nothing persists to disk.
     - Ensure commands are idempotent: repeated `create`/`delete` attempts must
       not duplicate or orphan conversations. Cover this with actor tests that
       duplicate dispatches while simulating reconnection and transient errors.
     - Limit queueing strictly to `.serverBacked` providers. Local-only
       transports bypass the queue and surface errors immediately to the caller.
     - Wire queue flushing into the session lifecycle. After every
       `(re)connect`, run `attach → hydrate → flushQueue()` and stop flushing if
       an `.error` surfaces; re-enqueue pending work before finishing the
       stream. Emit warn-level logs with structured metadata when retries
       exhaust.
     - `hydrate` always precedes `subscribe` for server-backed transports so the
       session replays history before live events resume.
     - Maintain idempotency across reconnects by tagging every operation with a
       client-generated `UUIDv4`. Servers echo the identifier, and
       `SessionRegistry` rejects any attempt to re-key queued work.

5. **Transport adapters**
    - **Common protocol shape**
      - Define `TransportConnection` under `Valdis/Core/v2/Transports` with the
        unified surface area consumed by all sessions:
        `send(_:) async throws`, `events() -> AsyncStream<ServerBackedSessionEvent>`,
        `cancel(id:)`, `provisioningEvents() -> AsyncStream<ProvisionEvent>`.
        `events()` exposes a hot shared stream bound to the live connection so
        new subscribers gain a view over the same source rather than spinning up
        parallel feeds. Default helpers (e.g. `send(json:)`) live in protocol
        extensions so concrete transports stay focused on I/O.
      - Conformers must be `Sendable` and expose `@Sendable` callbacks. They
        receive a `Clock<Duration>` dependency for deterministic tests and
        respect the session `SessionPolicy` deadlines (timeouts, backoff, ping
        cadence). Timeouts raise `TransportError.timedOut` so callers can
        translate into session errors consistently.
      - `ProvisionEvent` reflects the transport lifecycle (`.starting`,
        `.progress(metadata:)`, `.succeeded`, `.failed(error:)`). All transports
        emit the same sequence semantics: an initial `.starting`, optional
        `.progress`, a single terminal `.succeeded` or `.failed`, then finish the
        stream. Tests assert this ordering.
      - Provide uniform timing defaults via `SessionPolicy`: `eventBuffer = 128`
        for `AsyncStream`, `.serverBacked` reconnect delay of `0.1s`,
        `pingInterval = 30s`, `missedPings = 2`, and REST `requestTimeout = 10s`
        with linear retry (`step = 0.2s`, cap `2s`, maximum five attempts`).
   - **Strategy reference**
      - Document the supported combinations and align adapter behaviour with the
        session queueing rules. Use the breakdown below when wiring transport
        factories so reconnect cadence, heartbeat policy, and queue discipline
        stay in sync across adapters.
      - `serverBacked × remote`
        - Reconnect immediately with a fixed ~`0.1s` delay until
          `SessionPolicy` aborts the pipeline (no exponential backoff).
        - Enable `ping`/`pong` heartbeats. Two consecutive misses trigger an
          immediate disconnect followed by `attach → hydrate` before live
          subscription resumes.
        - Maintain a `ConversationOp` queue. Flush only after the
          `attach → hydrate` pipeline completes; subscribe afterwards.
        - Emit warn-level logs when retries exhaust so QA can spot stuck
          sessions.
      - `serverBacked × onDevice`
        - Use the same reconnect cadence but clamp delays to `0.05s…0.1s` to
          avoid busy loops on loopback transports.
        - Disable heartbeats (the channel is local), otherwise follow the same
          queue discipline: `attach → hydrate → flush` and subscribe last.
        - Treat failures as local process errors while still bubbling the final
          error immediately once retries end.
      - `http × (onDevice | remote)`
        - No persistent connection exists. Perform retries per request with the
          linear schedule (`0.2s`, `0.4s`, `0.6s`, …) capped at `2s` and a
          maximum of five attempts.
        - Heartbeats do not apply. Skip the `ConversationOp` queue entirely and
          avoid hydrate—the history stays local to the caller.
        - Let each request enforce idempotency. Surface retry exhaustion via a
          provisioning `.failed` event.
      - `onDevice × (inApp | onDevice)`
        - Do not establish a transport session. Execute operations once without
          reconnects or session-level retries.
        - Heartbeats and queues never run; history is local and callers manage
          recovery directly.
   - **WebSocketConnection**
     - Handshakes accept `{ url, headers, queryItems }`, perform the upgrade, and
       pipe frames through the shared `ServerBackedCodec`. Binary/text parsing
       never escapes the adapter—sessions only see
       `AsyncStream<ServerBackedSessionEvent>`.
      - Configure `AsyncStream` with `.bufferingOldest(SessionPolicy.eventBuffer)`
        and forward `CancelID.session` cancellation into `WebSocketTask.cancel()`.
        Only emit one terminal `.error` before finishing. Heartbeats (`ping` →
        `pong`) run on the supplied clock and log misses at warn level before
        triggering the reconnect cadence from the strategy matrix (no
        exponential backoff for server-backed transports).
     - All `send` invocations encode payloads via the codec and log structured
       metadata (`kind`, `identifier`, `attempt`). Backpressure surfaces as
       `TransportError.droppedPayload` so upstream callers can retry or fail the
       session.
    - **RestConnection**
     - Model stateless requests (`execute(_ request: RestCommand) async throws ->
       ServerBackedSessionEvent?`). Commands translate into HTTP requests using
       shared encoder/decoder instances pinned to the `SessionPolicy`
       `jsonDateStrategy`.
      - Deduplicate idempotent commands with a request cache keyed by
        `{ commandId, bodyHash }`. Retries honour the shared linear policy and
        stop once `SessionPolicy.maxRetryCount` is exceeded, surfacing
        `.failed(error: TransportError)` via the provisioning stream.
     - REST transports emit events by returning synthetic
       `ServerBackedSessionEvent` values. When no event is expected (e.g. GET
       lookups), return `nil` so sessions skip stream emission while still
       observing provisioning progress.
   - **LocalExecutor**
     - The local executor runs synchronous closures immediately but still
       conforms to `TransportConnection`. It wraps execution in a
       `Task<ServerBackedSessionEvent?, Never>` so tests can simulate async
       hops. Errors translate into `.localFailure` without retry.
     - Provisioning emits `.starting` followed by `.succeeded` as soon as the
       closure returns. When closures throw, emit `.failed(error:)` and finish.
       The executor never attempts reconnection.
   - **Unsupported combinations**
     - The factory that resolves transports switches on
       `(StorageKind, ConnectionType)`. Unknown permutations throw
       `ProviderError.unsupportedCombination(StorageKind, ConnectionType)` and
       log warn-level metadata (`storageKind`, `connectionType`, `capability`).
       Tests under `Transports` assert the error path so future additions cannot
       skip the logging requirement.
       - Document the supported matrix inside the factory file via `///`
       comments that reference the strategy reference above. Keep the
       documentation and
       regression tests in lock-step so drift is caught during provider rollout.

6. **Native capabilities** (✅ live for LLM providers)
    - `LlmCapabilityFactory.liveValue` теперь всегда создаёт нативные реализации
      (`OllamaLlmCapability` и `ServerBackedLlmCapability`). Переходный мост
      `LegacyLlmCapabilityAdapter` удалён, поэтому новые и старые дескрипторы
      используют один и тот же v2-пайплайн. STT/TTS фабрики по-прежнему
      возвращают `.unsupported`, пока для них не появятся собственные
      реализации на следующих фазах.

## Phase 4 — Storage alignment

1. **Temp entities**
   - Add `TempConversation` alongside `TempMessage` in the local SwiftData
     configuration. Both entities should share the same `id` as their durable
     counterpart when promoted.
   - Extend `WorkflowStorageClient` with helpers to create, promote, and delete
     temp records transactionally.
   - Add explicit assertions and tests ensuring promotions never mutate the
     identifier when moving records from temp to durable storage.

2. **@Query rendering guide**
   - Document the merge flow in `docs/architecture.md`: run two `@Query`
    requests (durable + temp), deduplicate by the client-supplied identifier, and sort by
     `(createdAt, id)` before rendering.

## Phase 4b — History synchronisation hookup

> Подробные правила temp-first синка описаны в
> [`docs/chat-history-sync-plan.md`](chat-history-sync-plan.md), а структура файла
> зафиксирована в [`docs/sync-state-json.md`](sync-state-json.md). Этот этап
> переносит их в новый сессионный стек без регрессий v1 UI.

1. **Introduce a dedicated provider**
   - Add `v2/HistoryProvider` protocols plus `ServerBackedHistoryProvider` and
     `LocalHistoryProvider` implementations. Both expose
     `hydrate(since:) -> [HistorySyncEvent]` and `events() -> AsyncStream<HistorySyncEvent>`.
   - Keep transports hidden behind the provider; it consumes session events and
     translates them into storage edits via `WorkflowStorageClient`.

2. **Persist sync cursors outside SwiftData**
   - Implement `HistorySyncStateClient` (an actor under `v2` dependencies) that
     хранит данные по схеме из [`sync/state.json`](sync-state-json.md) в каталоге
     `Application Support/sync/state.json`.
   - Expose load/save APIs so reducers can read the cursor before attach and
     advance it only after confirmed server updates, соблюдая правила валидности
     из JSON-гайда.

   - When the active LLM or history provider changes, wipe `sync/state.json` per
     [`HistorySyncStateClient.reset()`](sync-state-json.md) and trigger a fresh
     conversation list + active history sync so reconnects start from a neutral
     cursor before hydrating again; server-backed history also resynchronises on
     reconnect and after app activation to keep cursors current.【F:Valdis/Core/Presentation/Selection/SelectionChangeMonitor.swift†L9-L155】【F:Valdis/Core/Presentation/Selection/SelectionContextProvider.swift†L20-L197】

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
   - **Cursor propagation**
     - WebSocket handshakes include the persisted `(sinceTimestamp,
       lastMessageID)` pair so reconnects resume from the precise
       `(updatedAt, id)` tuple captured in
       [`docs/chat-history-sync-plan.md`](chat-history-sync-plan.md) и структуру
       курсора из [`docs/sync-state-json.md`](sync-state-json.md). REST
       transports owned by the server pass the same tuple as query parameters or
       request headers. Ollama / other client-owned REST integrations do not
       hydrate from the server, so they omit the cursor entirely and rely on
       local storage.
   - **Deduplication + ordering**
     - Before writing inbound history, providers compare payloads against the
       `(updatedAt, id)` cursor and drop anything that is older or equal so
       duplicate deliveries stay idempotent. Successful inserts advance the
       cursor using the lexicographically greatest pair from the batch to match
       the sync plan’s ordering guarantees.
   - **Transport-specific behaviour**
     - WebSocket transports replay the hydration batch immediately after
       `attach` using the cursor-aware handshake, then stream live events without
       re-sending the cursor until the next reconnect.
     - Server-backed REST fetches include the cursor on every request so stateless
       polling keeps the same resume semantics as the WebSocket path.
     - Local-only providers skip remote hydration entirely but still emit
       `HistorySyncEvent` values so reducers can promote temps and maintain
       consistent ordering without moving the remote cursor.

6. **Testability — feature reducer layer (no UI snapshots)**

When writing tests, refer to [`docs/tests.md`](docs).

1. **Reducer attach & cancellation discipline**

   * Assert the `attach → hydrate → flush` order described in [`docs/architecture.md`](architecture.md) and confirm the reducer keeps history effects isolated behind `CancelID.history`.
   * Verify reconnect triggers respect the single-writer contract by asserting **no storage mutations** happen **before** the hydrate step completes.
   * Assert **`CancelID.history` reuse cancels** the previous subscription deterministically (no double streams).

2. **Cursor advancement & idempotency checks**

   * Exercise cursor reads/writes around `HistoryProvider.hydrate(since:)` and confirm advancement happens **only after server-confirmed events** (local edits don’t move the JSON cursor).
   * Include regression assertions for duplicate batches: repeated deliveries are dropped while preserving the last **lexicographically greatest** `(updatedAt, id)` pair from the batch.
   * On mixed-order batches, verify advancement uses the **greatest pair**, not “last processed”.

3. **History provider integration surface**

   * Cover the interaction between `HistoryProvider` and `WorkflowStorageClient`, ensuring **deduplication by `(updatedAt, id)`** and **transactional promotions** follow the merge flow (single transaction, then delete temps).
   * Validate merged `@Query` rendering stays stable when temps promote to durable entities: **final list sorted by `(createdAt, id)`**; no flicker/duplication.
   * Assert **`id` preservation** on `TempConversation/TempMessage → Conversation/Message` promotions (byte-for-byte).

4. **Projection contract (data, not views)**

   * Assert that reducers expose **projection models (DTO/VM)** with stable order and no duplicates; **no SwiftUI or SwiftData fetches inside Views**.
   * Negative test: projection stays stable across reconnect (no reorder unless data changed).

5. **Stream/termination semantics (reducer-visible)**

   * Ensure reducer observes **a single terminal `.error` then `finish()`** on fatal failure; subsequent events are ignored.
   * Cancellation via `CancelID.history` **finishes the stream**; re-attach starts a fresh stream without leaking the old one.

## Phase 5 — Feature migration (Selection → Root → List → Conversation)

Phase 5 migrates the production features to the `v2` session stack without
touching SwiftUI components. We reshape dependencies, storage access, and
`ViewState` while preserving the rendered UI. The detailed marching order lives
in [`docs/tasks/v2-phase5.md`](tasks/v2-phase5.md); the highlights below mirror
that document so Phase 5 stays aligned with the plan executed in previous
phases.

### Scope and constraints

- Work inside existing reducers, clients, and dependency wiring. `ViewState` can
  expand to surface new loading/progress state, but SwiftUI components and copy
  remain unchanged.
- Phase 5 builds on the storage alignment and history sync delivered in Phase 4;
  no feature should regress to v1 storage paths or reintroduce manual
  history configuration.
- Every step should avoid backtracking: finish Selection before promoting Root,
  then List, then Conversation, with a continuous inference flow spanning all
  subphases.

### 1. Selection (Onboarding / Settings / SetupHealthCheck)

- Reuse a single Selection flow across Onboarding, Settings, and
  `SetupHealthCheck`, all powered by `v2` clients (`ChatSelectionClient`,
  `ModelProvisioningRouter`). UI wrappers differ, but the reducer logic stays
  identical.
- `InitialSetupFeature` / `CapabilitySetupFeature` already target the new
  abstractions (`ModelProvisioningRouter`, shared `SelectionContext`) thanks to
  the Phase 4 foundation. Phase 5 confirms the wiring and surfaces provisioning
  errors, but wholesale reducer rewrites wait for the later Settings/List
  follow-ups.
- Model lists and progress events come exclusively from
  `ModelProvisioningRouter` and `ProvisionEvent`/`InstallableResource`; the
  history provider never influences model choices.
- Validation focuses on the handshake between `CapabilitySetupFeature` /
  `InitialSetupFeature` and `ModelProvisioningRouter`: hydration runs through
  the router task, selected providers surface via the shared `SelectionContext`,
  and provisioning errors surface without breaking the existing SwiftUI
  navigation stack.
- In `SelectionBootstrapper`, set LLM defaults first (model profile and inference
  parameters), then call `ensureHistorySelection()` and apply the guard
  `history = (providerKind == .serverBacked && connectionType == .remote &&
  !isLoopback(baseURL)) ? .serverBacked : .local`. Loopback URLs stay local; we
  document the guard now and defer explicit coverage to Phase 7.
- Retire the selection services from the v1 stack (`RealtimeProviderListService`, etc.);
  adapters talk only to `v2` clients.
- Checkpoint: Settings reuses the Selection flow without divergent logic, and
  Selection never reads/writes history sync cursors (those land in Root/List).

### 2. Root (Session bootstrapping)

- Connect `RootFeature` to `SessionRegistry` so attach/detach flows run entirely
  through the `v2` factories.
- Enforce the canonical boot sequence `attach → hydrate → flush → subscribe`: очередь уже подтверждает `attach → hydrate → flush` (`LlmSessionServerBackedQueueTests`), история — `attach → hydrate → stream` (`ChatShellPrototypeTests`). Phase 5 связывает flush и subscribe интеграционным тестом и подтверждает повторное использование `CancelID.history`.
- Шаг `reconcile(up)` между `hydrate` и `flush`, поднимающий локальные create/edit/delete перед подпиской, вынесен в Phase 6 (см. ниже). Phase 5 фиксирует существующую дисциплину без upstream sync.
- Checkpoint: Root no longer calls the v1 services; cancelling the Root scope
  tears down registry subscriptions cleanly.

### 3. List (History surface)

- Migrate list reducers to read merged Temp + Durable projections built in Phase
  4. Views continue reading from `ViewState`, so changes stay in storage clients
  and dependencies.
- Route all storage access through the `v2` `ConversationsClient` and
  `ChatWorkflowClient`, which in turn rely on `WorkflowStorageClient` as the
  single writer while preserving `(createdAt, id)` ordering and deduplicating on
  `(updatedAt, id)`.
- Checkpoint: list features no longer touch the v1 services directly and honour
  the shared storage/history alignment.

### 4. Conversation (Runtime session)

- Plug the active conversation reducer into `LlmSession` and
  `ConversationOperationQueue`, consuming `AsyncStream<LlmSessionEvent>` for
  runtime updates.
- Perform message promotions inside the Phase 4 transactions and advance history
  cursors only on confirmed events.
- Preserve the temp-first send queue: reducers hold pending `response.create`
  commands until the snapshot barrier confirms temps, then drain the queue in
  order (see [`docs/architecture.md`](architecture.md#llm-inference-high-level)).
- Handle error/fallback logic locally inside the Conversation feature. No
  feature flags: fallbacks are additive adapters only.
- Checkpoint: the runtime conversation is fully `v2` powered with the v1 code
  limited to local adapters.

### Cross-cutting: Inference flow discipline

- Maintain a single inference flow across all phases: request composition in
  Selection, session boot and hydration in Root, history projection in List, and
  event handling/promotion in Conversation.
- Honour the snapshot barrier: `response.create` commands stay queued until
  temp promotion confirms snapshot progress, then dispatch in order to avoid
  racing storage (documented in [`docs/inference.md`](inference.md#temp-first-confirmation-flow)).
- Enforce the event order `message.created → response.created → response.completed | response.failed | response.cancelled`. A new
  `message.created` immediately cancels the in-flight inference via
  `CancelID.llmStream(conversationID)`; the old stream emits a single
  `response.cancelled` followed by `finish()`.
- Guarantee concurrency hygiene: callbacks annotated `@Sendable`,
  `AsyncStream(bufferingOldest:)` with explicit termination handling, no
  non-`Sendable` crossings over `await`, and terminal `.error`/`response.cancelled`
  each leading to exactly one `finish()`.

### Documentation

- Keep `docs/tasks/v2-phase5.md` as the authoritative checklist and update this
  plan once subphases complete.
- Reflect final architecture in `docs/architecture.md` when the migration wraps.

## Phase 5 acceptance checklist

- [x] Selection flow uses only `v2` clients, powers Settings via reuse, and
      drops the v1 services.
- [x] Root reducer creates/destroys sessions through `SessionRegistry` and
      honours `attach → hydrate → flush → subscribe` with `CancelID.history`,
      добавляя покрытие, которое связывает flush очереди и подписку истории.
- [x] List feature reads merged history projections, preserves `(createdAt, id)`
      ordering, dedupes by `(updatedAt, id)`, and relies on `WorkflowStorageClient`
      as the single writer.
- [x] Conversation feature consumes `AsyncStream<LlmSessionEvent>`, performs
      promotions/history cursor updates per Phase 4, and keeps fallbacks local
      without feature flags.
- [x] Temp-first send queue enforced: `response.create` stays deferred until
      snapshot promotion confirms temps, then drains in order.
- [x] Inference flow is documented and integration-tested for event order and
      cancellation discipline.
- [x] Concurrency rules match `docs/codestyle.md`: callbacks `@Sendable`,
      `AsyncStream(bufferingOldest:)`, no non-`Sendable` values across `await`,
      terminal `response.cancelled`/`.error` each finish the stream once.
- [x] No feature flags introduced for the migration.
- [x] Event order verified: `message.created → response.created → response.completed | response.failed | response.cancelled`.
- [x] Non-blocking send confirmed: the send button stays enabled and new user
      messages render immediately.
- [x] Single active response guaranteed: a new `message.created` cancels the
      prior inference via `CancelID.llmStream(conversationID)` and the old stream
      ends with one `response.cancelled → finish()`.
- [x] Storage discipline on cancellation: temporary assistant messages never
      promote, and cleanup happens transactionally.
- [x] Never more than one stream per conversation; actor/session guards enforce
      single concurrency.
- [x] Projections, no cached arrays: features rely on `@Query` merges plus
      DTO/ViewModel projections rather than storing message arrays in TCA.
- [x] DI without new singletons: dependencies arrive via `@Dependency`/DI
      plumbing only.
- [x] No pre-hydrate writes: tests confirm storage stays untouched until hydrate
      completes.

## Phase 5 test focus

- Rapid-fire sends: three quick sends yield `response.cancelled` for the first
  two, with a single active stream and no token interleaving.
- Non-blocking UX: the send control stays active and user messages render
  instantly even if a prior cancellation is still in flight.
- Termination semantics: prior streams emit exactly one terminal
  `response.cancelled` and `finish()`, and `.error` is singular before finish.
- Promotion/cursor guarantees: cancellations never promote assistant temps, and
  history cursors advance only on confirmed server events.
- Snapshot barrier exercises: suspend snapshot to confirm sends stay queued, then
  resume and verify queued `response.create` requests execute in recorded order.
- Sendable/CancelID discipline: callbacks carry `@Sendable`, streams use
  `bufferingOldest:`, and reusing `CancelID.llmStream` cleanly cancels the prior
  stream.
- Loopback guard: loopback `baseURL` still forces `.local` history, but coverage
  moves to Phase 7 because the current product configuration never exposes a
  loopback override in Phase 5.

## Phase 6 — Bidirectional history reconcile

Phase 6 extends the Root bootstrapping flow with upstream reconciliation so
local drafts reach the server before history subscriptions resume. The detailed
checklist lives in [`docs/tasks/v2-phase6.md`](tasks/v2-phase6.md).

### Scope

- Build on the Phase 5 boot sequence. The canonical order becomes
  `attach → hydrate → reconcile(up) → flush → subscribe` for both the conversation
  queue and history subscription.
- Keep Selection/List/Conversation reducers unchanged aside from the new
  reconcile triggers; UI remains untouched.

### Goals

- Diff local conversations/messages against server snapshots and enqueue
  `create*`/`edit*`/`delete*` operations with client IDs before subscribing to
  history events.
- Maintain `no pre-hydrate writes`: storage mutations occur only after hydrate
  completes and reconciliation determines the delta.
- Preserve single-stream discipline by reusing `CancelID.history` across
  triggers and finishing prior subscriptions before the new one starts.

### Acceptance

- Root integration tests confirm the full sequence, warn-only logging on flush
  failures, and recovery after retries.
- Diff helpers remain idempotent; repeated triggers do not recreate server
  records or duplicate UI entries.
- Subscribers never see history events before flush completes, even when flush
  is delayed or fails.

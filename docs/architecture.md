# Orchestration layer (former “workflow”)

Valdis no longer funnels capability work through the monolithic `WorkflowRuntime`
actor. Each reducer now collaborates with a focused dependency surface to perform
provider IO, persist selections, and coordinate embedded services. The result is a
pure-TCA architecture that keeps side effects explicit while preserving the
single-writer guarantees described in the earlier runtime design.

> **Terminology refresh.** The legacy word “workflow” stuck around while the
> migration was in flight. To better match the current architecture, we are
> evaluating three candidate replacements:
>
> - **Orchestration layer** – highlights that the clients and sessions now act as
>   a conductor across transports and storage, without implying a single
>   long-lived runtime.
> - **Session pipeline** – emphasises the hot path where requests acquire an
>   `LlmSession`, stream events, and promote history, mapping closely to how the
>   capability stack behaves today.
> - **Capability mesh** – focuses on the dependency clients (`llm`, `stt`, `tts`,
>   storage) that interlock to serve reducers. This reflects the fact that each
>   capability can be swapped independently while preserving the shared
>   persistence guarantees.
>
> Until we settle on one label, documentation may reference both “workflow” and
> the candidate term side-by-side. Code symbol renames will follow once a final
> choice lands.

For code-level conventions referenced throughout this guide, see
[`docs/codestyle.md`](./codestyle.md).

## Responsibilities

- **Single writer** – `StorageClient` owns every mutation to SwiftData
  repositories. Reducers gather the desired edits and call the client, ensuring that
  writes remain serialised even though the work originates from multiple features.
  The live implementation wraps the existing `Storage` container so repositories and
  helper actors continue to enforce ordering. 【F:Valdis/Core/Dependencies/StorageClients.swift†L1-L136】【F:Valdis/Features/Setup/LLM/Model/LLMSelectionFeature.swift†L206-L240】
- **Capability orchestration** – LLM, STT, and TTS reducers resolve provider sessions
  through `SessionsClient`, perform network work, and emit
  feature-specific response values (for example,
  `LLMSelectionFeature.Action.Response` and `TTSSelectionFeature.Action.Response`).
  Because the logic now lives alongside UI state, progress and error handling stay
  local while persistence still routes through the storage client.
  Reducers no longer depend on a shared `RuntimeEvent` DTO; each domain maps
  provider output directly onto its scoped actions before updating state.
  【F:Valdis/Features/Setup/Capability/Providers/OllamaSetupFeature.swift†L96-L373】【F:Valdis/Features/Setup/Steps/TTS/TTSSelectionFeature.swift†L1-L520】【F:Valdis/Features/Setup/Steps/STT/Whisper/WhisperSelectionFeature.swift†L1-L460】
- **Realtime server coordination** – `RealtimeServerCoordinatorFeature` talks directly to
  `RealtimeServerRunner` via `RealtimeServerClient`. The coordinator
  used by SwiftUI no longer needs the runtime bridge and can stream status updates
  from the runner while remaining cancellable. All server runtime components that
  power this workflow (`RealtimeRoutes`, `RealtimeServer`, `RealtimeServerManager`,
  and the workflow runner itself) now live under `Valdis/ServerRuntime` to keep the
  Vapor-backed surface isolated from the client networking stack. 【F:Valdis/Features/WorkflowRoot/RealtimeServerCoordinatorFeature.swift†L1-L160】【F:Valdis/Features/RealtimeServer/RealtimeServerFeature.swift†L1-L260】【F:Valdis/ServerRuntime/RealtimeServerManager.swift†L1-L74】
- **Environment bootstrap** – `SelectionContextProvider` now invokes
  `SelectionBootstrapper` directly, keeping the initial seeding step actor-isolated
  without routing through a global runtime. 【F:Valdis/Core/Presentation/Selection/SelectionContextProvider.swift†L17-L119】【F:Valdis/Core/Composition/SelectionBootstrapper.swift†L11-L168】【F:Valdis/ValdisApp.swift†L300-L321】
- **Settings persistence** – `AppSettingsFeature` now depends on a lightweight
  `DefaultsClient` for `UserDefaults` IO. The client exposes synchronous getters,
  mutation closures, and `AsyncStream` observers so the reducer remains the
  single source of truth while reacting to changes written from other processes
  in the shared app-group suite. SwiftUI views bind directly to the
  `StoreOf<AppSettingsFeature>`, eliminating `@AppStorage` wrappers and keeping
  persistence side effects inside the reducer. Initial setup flows and the
  realtime connector derive their bindings from the store while dispatching
  mutations back through reducer actions. 【F:Valdis/Core/Dependencies/DefaultsClient.swift†L1-L116】【F:Valdis/Features/Settings/AppSettingsFeature.swift†L1-L194】【F:Valdis/Features/InitialSetup/Setup/InitialSetupView.swift†L5-L106】【F:Valdis/Features/Setup/Steps/Server/ServerSetupView.swift†L19-L220】【F:Valdis/Features/RealtimeServer/RealtimeServerFeature.swift†L1-L200】【F:Valdis/Features/Setup/SetupTabsView.swift†L9-L96】

## Intent flow today

1. Reducers receive strongly typed actions (e.g. “refresh TTS voices”) from SwiftUI.
2. The reducer triggers the appropriate effect, resolves provider sessions via
   `SessionsClient`, and performs the transport call.
3. Results stream back as reducer-defined response values so the rest of the feature
   can reuse its existing event-handling logic while still working purely through
   reducer actions.
4. Any persistence happens through `StorageClient`, which writes to SwiftData
   and updates derived caches such as `InstallableResourceRepo`.

This keeps the intent/response contract identical to the previous runtime while
making the orchestration testable with `TestStore`—effects can now be asserted
inline instead of having to stub a global actor.

## Capability sessions and workflow clients

`SessionsClient.live` now instantiates capability sessions directly via the
v2 factories (`LlmCapabilityFactory`, `SttCapabilityFactory`, `TtsCapabilityFactory`).
Each closure that features invoke spins up the matching session actor, waits for the
domain event (`providerModelListResponse`, `SttSessionEvent.modelSupportResponse`,
`TtsSessionEvent.voiceListResponse`, or provisioning progress), and tears the actor
down once the result is delivered. This eliminates the legacy `SessionFactory` /
`LLMProvider` stack while keeping reducers free of transport state and preserving
buffered event handling. 【F:Valdis/Core/Dependencies/SessionsClient.swift†L1-L250】

### LLM capability factory

`LlmCapabilityFactory.liveValue` маршрутизирует HTTP-дескрипторы Ollama в нативный
`OllamaLlmCapability`, а серверные дескрипторы создают `ServerBackedLlmCapability`
поверх выбранного транспорта. Legacy-мост удалён: фабрика больше не обращается к
`LLMProvider`, и fallback-веток на `LegacyLlmCapabilityAdapter` не осталось.
Тесты подтверждают, что HTTP- и серверные ветки испускают ожидаемую
последовательность событий и не дергают легаси-провайдеры.【F:Valdis/Core/v2/Dependencies/LlmSessionDependencies.swift†L10-L55】【F:Valdis/Core/v2/Capabilities/LlmCapabilityFactory.swift†L1-L88】【F:ValdisTests/v2/OllamaLlmCapabilityTests.swift†L1-L376】【F:ValdisTests/v2/Chat/ChatConversationFeatureTests.swift†L820-L1112】

> **Migration note:** the incremental rollout of the next-generation session stack
> is archived in [`docs/done/session-migration-plan.md`](done/session-migration-plan.md). That
> plan kept the v2 transports in a parallel pipeline until chat and setup flows
> could consume capability factories directly. All experimental types still live
> under the dedicated `v2` hierarchy so history remains intact, but the bridge to
> the v1 provider interfaces has now been removed.

## Next-generation session topology

The pure-TCA migration exposed a cleaner division of responsibilities for the
next iteration of provider orchestration. The plan below captures the moving
parts and how they collaborate without leaking transport rules into features.

### Participants

- **Features (TCA domains)** – `ChatShellFeature` owns provider selection and
  attachment, while children such as `ChatListFeature`, `ChatConversationFeature`,
  `VoiceInputFeature`, and `TtsPlaybackFeature` render UI and dispatch commands.
- **Dependency clients** – thin wrappers (`llm`, `stt`, `tts`, `storage`,
  `defaults`) that features call to acquire sessions, persist history, or observe
  shared state.
- **`SessionRegistry`** – an `actor` that shares capability sessions by
  descriptor, reference-counts consumers, and tears down idle sessions.
- **Domain sessions** – `LlmSession`, `SttSession`, and `TtsSession` actors that
  execute commands and emit domain events.
- **Transport/execution layer** – `WebSocketConnection`, `RestConnection`, and
  `LocalExecutor` implementations that hide protocol details.
- **Server (optional)** – responds to commands, records its own history, and
  streams events to clients over the active transport.

### Provider descriptor & policies

`ProviderDescriptor` remains the passport for a provider: kind, base URL,
credentials, `connectionType`, and now an optional `endpointScope`. The
connection type is explicit (`.local` / `.rest` / `.webSocket`) so adapters can
choose transports and reconnection logic without additional metadata. The
endpoint scope lives on `ProviderInstance` (defaulting to
`.unknown`) and is threaded unchanged into the descriptor so future policy work
can distinguish fully local and remote runtimes without breaking storage.
Features can ignore the value until we start applying scoped retry or keep-alive
rules.

Policy objects (`policy(for:)`) derive timeouts, backoff windows, and keep-alive
behaviour from the descriptor. `webSocket` sessions, for example, can opt into
aggressive liveness probing, while `rest` sessions restrict retries to
idempotent work.

### Capability facets and storage responsibilities

- **Capability protocols** – `Valdis/Core/v2/Capabilities` now houses
  first-class protocols for every capability. `LlmCapability`, `SttCapability`,
  and `TtsCapability` expose async methods for model listing, inference, and
  lifecycle control plus typed event streams (`AsyncStream<LlmSessionEvent>`,
  etc.). Each inference-style call leans on typed parameter objects that are
  already part of the selection flow: `LlmInferenceRequest` carries
  `LLMParams?`, `SttTranscriptionRequest` bundles a client-generated ID with
  `STTParams?`, and `TtsSynthesisRequest` pairs the synthesis ID with
  `TTSParams?`. STT stays intentionally small for the WhisperKit-backed
  rollout—the protocol exposes idempotent `startTranscribe` /
  `endTranscribe` commands keyed by transcription ID so adapters can replay
  operations safely after reconnects without inventing bespoke DTOs. LLM
  providers continue to multiplex all transport output through the shared
  `events()` stream—`createResponse(_:)` simply initiates work and the
  existing session publisher emits the resulting `LlmSessionEvent` values.
  Optional
  facets keep the API modular: providers advertise
  `modelProvisioning` (for install helpers) and `conversationsFacet` (for
  server-backed conversation control) without forcing reducers to downcast.
  Every request/response type lives next to its protocol, remains `Sendable`
  and `Equatable`, and leans on the new codec payloads instead of the v1 DTOs.
  Shared errors bubble up through `ProviderError`, which includes an
  explicit `.unsupportedCombination(StorageKind, ConnectionType)` case so we
  can log unsupported permutations.

- **Model storage API** – Providers already declare a `StorageKind` for each
  resource. v2 adapters expose storage-facing helpers that reflect those
  semantics instead of forcing features to infer behaviour:
  - `.appSupport` → `downloadModel()` returns the on-disk location while also
    yielding a progress stream.
  - `.system` → `ensureModelAvailable()` checks or installs the system resource
    without exposing file paths.
  - `.providerLocal` → `pullModel()` negotiates with the third-party runtime
    (e.g. Ollama) and surfaces both size and progress when available.
  - `.bundled` / `.remote` → read-only; no download helpers surface because the
    assets are either shipped in the app bundle or streamed by the server.
  These helpers live on capability-specific v2 interfaces so reducers can switch
  on `StorageKind` without branching on provider identity. Each adapter routes
  through a `ModelProvisioningRouter`, yielding a uniform
  `AsyncStream<ProvisionEvent>` (`started` / `progress` / `completed` /
  `failed` / `cancelled`). Keeping the routing in a single place buys
  compiler-enforced exhaustiveness: when a new case joins the enum the adapter
  stops compiling until the switch is updated. Unknown combinations route
  through `ProviderError.unsupportedCombination`, which logs at warn level
  before surfacing to reducers. Lifecycle-specific routing follows the same
  pattern via `CapabilityConnectionRouter`, ensuring
  `ConnectionType`-specific behaviour stays centralised and logged when
  unsupported.
- **Conversation authority** – Some transports own server-side history while
  others rely entirely on the client. `ProviderDescriptor` therefore derives a
  computed `conversationAuthority`:

  ```swift
  enum ConversationAuthority { case client, server }
  extension ProviderDescriptor {
      var conversationAuthority: ConversationAuthority {
          kind == .serverBacked ? .server : .client
      }
  }
  ```

- **LLM conversation facet** – Providers whose authority is `.server` implement
  an optional `LlmConversationsFacet` (`createConversation(id:title:)` /
  `editConversation(id:title:)` / `deleteConversation(id:)`). Client-led providers
  supply a no-op facet so the
  reducer code path stays identical regardless of transport. The facet never
  writes to SwiftData directly—it issues commands, while `HistoryProvider` +
  `StorageClient` remain responsible for applying events. Factories hand
  reducers the correct facet implementation; reducers never downcast with
  `as?`. Facet calls must be idempotent so retries or reconnects remain safe.
  The adapter-level `switch` now branches on `providerKind`: `.serverBacked`
  descriptors resolve the real facet, whereas every other kind returns a
  no-op implementation. This keeps the routing local to adapters while letting
  the compiler enforce exhaustiveness when a new provider kind lands.

- **Conversation operations queue** – Server-backed providers replay
  conversation commands after reconnects. Each session keeps an idempotent
  queue of `ConversationOp` values (`create` / `edit` / `delete`) so offline work is
  retried once connectivity returns. Client-led providers skip the queue and
  apply operations locally, but they still surface the same events for reducers
  because promotions always flow through `HistoryProvider`.

- **Session policy injection** – Sessions are constructed with a `SessionPolicy`
  (timeouts, backoff, keep-alive) provided by the factory so features never
  branch on descriptor details. Policies determine reconnect cadence and stream
  buffering without leaking transport heuristics to reducers.

- **Stream semantics** – Each session exposes an `AsyncStream` configured with a
  `droppingOldest` buffer. On cancellation or fatal errors, sessions emit a
  single `.error` event and finish the stream so reducers can perform consistent
  teardown logic.

- **Sendable + Equatable payloads** – Capability protocols and the enums they
  surface must conform to both traits so reducers can use them inside TCA state
  and unit tests without additional wrappers. UI adapters remain the only
  `@MainActor` entry points.

- **Session registry keys** – The registry indexes sessions by a dedicated
  `SessionKey` struct composed of capability, provider ID, base URL, and
  `connectionType`. Unit tests assert hash stability and collision-free lookups
  so ref-counting remains deterministic.

> ℹ️  Before starting Phase 3 implementation work, run the mini pre-flight in the
> migration plan to confirm `SessionKey` coverage, `ProviderError` logging, and
> stream termination rules are all in place. See the
> [`Phase 3` section](done/session-migration-plan.md#phase-3--parallel-session-stack)
> for the checklist.

These facets ship alongside the capability protocols defined for Phase 3 of the
session migration plan (see
[`docs/done/session-migration-plan.md`](done/session-migration-plan.md)), keeping UI code
ignorant of provider-specific quirks.

### Lifecycle

- **Attach (`ChatShellFeature.onAppear`)** – the shell selects active providers
  and asks the registry for each required session. It subscribes to the session
  `events()` streams using cancellable IDs.
- **Detach (`ChatShellFeature.onDisappear`)** – the shell cancels subscriptions
  and releases each session. Once reference counts drop to zero the registry
  tears the session down.

### Command path

1. A feature sends a command through its dependency client into the matching
   session.
2. The session resolves transports for the descriptor via `TransportFactory`
   before constructing a capability and then executes the request.
   - For `connectionType == .serverBacked` the session drives
     `ServerBackedLlmCapability` with both the WebSocket and REST transports.
     The capability issues lifecycle REST calls (`/v1/llm/models`,
     `POST/DELETE /v1/llm/responses`, conversation mutations) while consuming
     the WebSocket stream. It emits `.connected`/`.responseCreated` eagerly,
     tracks in-flight `responseID`s for cancellation, and exposes provisioning
     progress through the shared transport.【F:Valdis/Core/v2/Capabilities/LlmCapabilityFactory.swift†L63-L108】【F:Valdis/Core/v2/Capabilities/ServerBackedLlmCapability.swift†L1-L335】【F:Valdis/Core/v2/Conversations/Facets/ServerBackedConversationsFacet.swift†L1-L74】
3. Any server confirms work and pushes events (`message.created`,
   `response.created`, `response.completed` / `failed` / `cancelled`).
4. Clients observe events from `events()` to persist history through `storage`
   (single-writer) and update UI state.

### Provider switching

When the shell selects a new provider it performs a *reattach*: cancel existing
subscriptions (freeing previous cancellable IDs), request new sessions from the
registry, and subscribe to their `events()` streams.

### Retries & reconnection

Sessions encapsulate reconnection and retry logic based on the descriptor:

- **`webSocket`** – maintains a single shared link, monitors liveness, performs
  backoff reconnects, and keeps the feature surface unaware of transport churn.
- **`rest`** – performs discrete HTTP/S calls without long-lived links; retries
  only idempotent requests.
- **`local`** – executes on-device without networking, surfacing only local
  failures or cancellations.

### Errors, cancellation, and backgrounding

- Features launch long-lived effects with cancellable IDs so repeated actions
  automatically stop previous work.
- User cancellations flow through the session and transport, mirroring the
  original request.
- Errors arrive as events that features map onto UI state and persistence.
- When a feature/background transition occurs, subscriptions are cancelled and
  re-created on return. If a connection must stay alive globally the shell owns
  that responsibility rather than child features.

### Unified event contract

Each session publishes a single stream of events that begins with connection
status changes (`connected`/`disconnected`) and continues with domain payloads
(`message.created`, `response.created`, `response.completed` / `failed` /
`cancelled`). Features remain oblivious to transport mechanics—they react to
events and issue commands through their clients.

> **Phase 1 status:** The new `v2` stack now ships `ServerBackedKind`,
> `ServerBackedEnvelope`, `ServerBackedEvent`, and `ServerBackedSessionEvent`
> alongside a resilient `ServerBackedCodec`. These types live under
> `Valdis/Core/v2` and surface a typed `AsyncStream` via `LlmSession.events()` so
> reducers can start experimenting without touching the previous runtime. Unknown
> `kind` values downgrade to `.unknown` while logging, ensuring forward
> compatibility during the rollout.

### Storage model

Servers record their own history when applicable. Clients persist local history
exclusively by reacting to session events (with optimistic coalescing when
needed) through the storage client, preserving the single-writer rule.

The net effect is clear separation: features choreograph the *intent*, sessions
execute and report *progress*, the registry manages *lifecycle*, and transports
provide the plumbing.

## LLM inference (high-level)

The LLM stack keeps features in charge of orchestration while sessions execute
the work and `StorageClient` remains the single writer. The pipeline now
threads the **temp-first confirmation** flow into every send: reducers stage work
locally, wait for a snapshot barrier, and only then authorise network
`response.create` calls. Transport details never leak into reducers, preserving a
consistent API whether inference runs locally (`local`), over `rest`, or via the
`webSocket` transport.

### Ownership

- **Reducers** – orchestrate flows as effects (start/cancel/retry), maintain UI
  state, assign `CancelID`s, and hold a queue of deferred `response.create`
  commands until the current snapshot confirms temps.
- **`LlmSession`** – executes commands according to `connectionType` and emits
  domain events (`connected`, `message.created`, `response.created`,
  `response.completed` / `failed` / `cancelled`).
- **`StorageClient`** – stays the single writer that persists history,
  reconciles optimistic records, and performs transactional promotion of
  temps to durable entities.

### Snapshot-first pipeline

1. **Buffer & stage** – `ChatConversationFeature` captures user input, creates a
   `TempConversation` if needed, writes paired `TempMessage` records (user and
   assistant shells with `isAcknowledged = false`), marks the conversation as
   `sending`, and clears the UI buffer.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L156-L268】
2. **Establish the barrier** – reducers ensure a snapshot sync is running for the
   active conversation. While the sync is pending, all durable writes and
   outbound `response.create` events are deferred to the send queue, but the UI
   renders temps immediately so the conversation appears responsive.
3. **Kick off coordination** – `flushEffect` resolves the active provider,
   transitions the conversation to `streaming`, and hands the
   `ProviderResponseCreateEvent` to the deferred queue so it can be released
   once the barrier drops.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L562-L592】
4. **Reserve the session** – `ChatCoordinator` cancels any prior
   response, reserves an `LlmSession` via `SessionRegistry`, and prepares an
   `LlmInferenceRequest` with the staged IDs. As documented in the
   temp-first confirmation flow, the coordinator only forwards the request when
   snapshot confirmation signals that temps are durable (see
   [`docs/inference.md`](./inference.md#temp-first-confirmation-flow)).
   【F:Valdis/Core/Dependencies/ChatClient.swift†L115-L276】
5. **Confirm via snapshot** – the snapshot sync promotes every temp that the
   server already acknowledged (`isAcknowledged = true`) and advances the
   checkpoint. Once the snapshot completes, reducers drain the deferred queue,
   dispatching `response.create` events sequentially.
6. **Stream & reconcile** – `LlmSession` emits `message.created` and
   `response.*` events. Reducers update conversation state (`streaming`, `idle`,
   `error`), promote matching temps within a single storage transaction, delete
   the temporary shells, and record terminal events so the workflow can release
   the active response handle.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L432-L616】

### Deferred send queue

Reducers never interleave durable writes with unconfirmed sends. They maintain a
per-conversation queue of pending `response.create` commands and only drain it
after snapshot confirmation (see [`docs/inference.md`](./inference.md#temp-first-confirmation-flow)).
This ensures retry cycles cannot outrun storage promotion and that idempotent
server APIs remain the sole source of truth for message acknowledgement.

```mermaid
flowchart TD
    A[Reducer receives user input] --> B[Write TempConversation/TempMessage]
    B --> C[Ensure snapshot sync running]
    C --> D[Enqueue response.create request]
    D -->|Snapshot confirmed| E[Promote temps → Message]
    E --> F[Drain queue via ChatCoordinator]
    F --> G[LlmSession streams events]
    G --> H[Reducers reconcile + update UI]
```

While the barrier is active, reducers continue to accept new user input—the
queue simply grows, and each entry carries the identifiers needed to resume
after reconnects or app restarts. When conversation authority is server-backed,
the queue also coordinates with `ConversationOperationQueue` so lifecycle
commands (`createConversation`, `editConversation`, `deleteConversation`) obey
the same snapshot discipline.【F:Valdis/Core/v2/Conversations/ConversationOperationQueue.swift†L1-L161】

### Transport-agnostic event contract

- `connected` / `disconnected(error?)`
- `message.created`
- `response.created`
- `response.completed` / `response.failed` / `response.cancelled`
- Sessions guarantee ordering per conversation and support resuming after
  reconnect.

The `v2` stack wraps these primitives in domain-specific enums so reducers only
handle typed payloads:

- `LlmSessionEvent` surfaces connection changes, provider model responses, and
  every LLM event (`message.created`, `response.*`) as dedicated cases while
  still exposing `.unknown` for forward-compatible payloads.
- `SttSessionEvent` and `TtsSessionEvent` mirror the same shape (connected /
  disconnected / error plus domain payload placeholders) so future codec work
  can plug into transports without rewriting TCA surfaces.

### Cancellation & retries

- Reducers launch long-running effects with `CancelID`s so reissuing `start`
  automatically cancels the previous run.
- Sessions encapsulate retry policy per transport:
  - **`webSocket`** – reconnect with backoff while keeping features unaware of
    transport churn.
  - **`rest`** – retry only idempotent calls.
  - **`local`** – no network retries; `TempMessage` makes crash recovery
    deterministic.

### Algorithm placement

The entire flow lives in TCA: reducers plus their effects orchestrate every
step, sessions execute the work, and `StorageClient` remains the single
writer.

1. Create `TempConversation` (when needed) and `TempMessage(.user)` with
   client-generated IDs, then enqueue the matching `response.create` command.
2. If the provider advertises an `LlmConversationsFacet` with server authority,
   enqueue lifecycle operations (`createConversation(id:title:)`,
   `editConversation(id:title:)`) in the same queue so they execute after the
   snapshot barrier. Providers without the facet simply skip the command.
3. Subscribe to `events()` with a `CancelID` and monitor both session events and
   snapshot completion signals.
4. React to `message.created`, `response.created`, and
   `response.completed` / `failed` / `cancelled` to persist via
   `StorageClient` and update UI-facing state in the reducer.
5. Reconcile temps by promoting permanent records with the same IDs and deleting
   the temps in the same transactional effect, handle cancellations, and surface
   retry affordances. Soft-deletes (`isDeleted == true`) follow the same
   promotion path so UI merges continue to deduplicate by ID.

`LlmSession` stays UI-agnostic—it only executes commands and reports progress.
`SessionRegistry` manages lifecycle and sharing so features never touch
transports directly.

### Migration note

The snapshot-gated send queue replaces the legacy “send immediately, reconcile
later” workflow runtime. Reducers now own the backlog, temp promotion acts as
the confirmation gate, and `response.create` no longer races ahead of storage
promotion. Existing realtime runners stay on the same capability contracts, but
the legacy provider pipeline is considered retired—new work should follow the
queue-first order captured above and in [`docs/inference.md`](./inference.md).

### Scope

`TempConversation` and `TempMessage` apply to LLM inference only. STT/TTS domains
follow their own flows and do not rely on this optimistic layer.

### Rendering data in SwiftUI

- Source UI directly from SwiftData using `@Query`. TCA stores hold UI state,
  flags, and selection only—never arrays of messages or conversations.
- Maintain two configurations: one for durable models (eligible for iCloud) and
  a local configuration for temps so temporary data never syncs accidentally.
- In views:
  - Issue **two** `@Query` requests per list—one for the durable model and one
    for its temp counterpart—with identical predicates (e.g. filtering by
    `conversationId`).
  - Merge in memory: build a `Set` of durable IDs, append temps whose IDs are not
    present, then sort the merged array by `(createdAt, id)` before rendering so
    the timeline stays stable even when promotions occur mid-render.
  - Promote temps inside a single transaction (`StorageClient`): create
    the durable record with the same ID and delete the temp so intermediate UI
    frames deduplicate correctly. Even if SwiftUI renders during the transition,
    ID-based deduplication prevents duplicates.
- `@Query` operates on one model type at a time. Using two queries and merging
  them in a computed property is the intended approach and keeps reducers free of
  persistence concerns.
- If the view needs a unified render type, map both models into a lightweight
  `MessageRenderable` struct while leaving the queries type-specific.
- Keep temps and durable records as separate model types rather than a shared
  schema with a flag—otherwise accidental configuration mistakes can sync temp
  data to iCloud. Distinct models in distinct configurations make the split
  explicit.

### Implementation checklist

- Add `TempConversation` and `TempMessage` to the local SwiftData configuration.
- Generate client-side IDs when creating temp records.
- Implement a promotion effect that writes the durable model with the same ID
  and deletes the temp in one call through `StorageClient`.
- Render conversations and messages by merging durable and temp query results in
  memory with ID deduplication and `(createdAt, id)` sorting.
- Keep TCA stores focused on UI state, leaving data fetching to `@Query`.

## History synchronisation integration

The joint checklist in [`docs/tasks/sync-and-inference.md`](tasks/sync-and-inference.md)
describes how reducers, providers, and queues ship temp-first sync alongside inference.
[`docs/chat-history-sync-plan.md`](chat-history-sync-plan.md) keeps the storage-specific rules,
and both references align with the SwiftData contract from [`docs/tasks/sync-state-json.md`](tasks/sync-state-json.md).
Together they plug directly into the parallel session stack inside the `v2` namespace:

- **Dedicated provider** – History IO flows through a `HistoryProvider`
  dependency injected into features. The default implementation,
  `ServerBackedHistoryProvider`, returns `HistorySyncResponse` values for every
  explicit client request, while `LocalHistoryProvider` mirrors the same
  interface for offline-only profiles. Both live in `v2` alongside the new
  sessions and expose `hydrate(request:)` for request-scoped batches plus
  `subscribe()` for the server-initiated live stream.
- **Cursor state client** – Persist `(lastSyncTimestamp, lastMessageID, snapshotBatchID)`
  via a dedicated `HistorySyncStateClient` actor that writes through the
  `historySyncState` configuration in the shared SwiftData container. The actor
  follows the [`HistorySyncState` schema](tasks/sync-state-json.md) and keeps
  the main storage single-writer contract intact by sharing the same
  transaction as message promotion.
- **Attach order** – `ChatShellFeature` first loads the cursor, calls
  `HistoryProvider.hydrate(since:)`, then subscribes with `CancelID.history`
  before any commands run. Only confirmed server updates advance the cursor;
  local edits leave it unchanged.
- **Storage ordering** – SwiftData repositories keep the exact ordering rules
  from the sync plan: conversations by `updatedAt` descending, messages by
  `(createdAt ascending, seq)`. Sessions still emit
  `message.created → response.created → response.completed | response.failed |
  response.cancelled`, and promotions remove temp rows inside the same
  transaction.
- **Sync vs. live channels** – `hydrate(request:)` is the catch-up path: the
  client declares the last durable timestamp for the conversation, and the server
  responds once with `HistorySyncResponse { requestID, messages, error? }` where
  `messages` are full snapshots newer than the supplied cursor (no mutation
  deltas). No request means no payload. `subscribe()` is a client-initiated
  live stream that stays open while the server decides when to push individual
  `messageCreated`/`messageUpdated`/`messageDeleted` and
  `conversationCreated`/`conversationUpdated`/`conversationDeleted` events
  without `requestID` because they are not tied to a client request.
- **Conversations** – History batches never include conversation metadata.
  Features fetch the authoritative list through a dedicated
  `HistoryProvider.conversations()` call and upsert locally based on timestamps.
- **Server payload contract** – Every batch delivered through the sync channel
  arrives inside a `HistorySyncResponse` that mirrors the client `requestID`,
  carries a refreshed `updatedAt`, and includes an `isDeleted` flag (`true`
  only for soft deletes). Clients treat all deliveries as idempotent upserts
  that preserve `createdAt` and keep `seq` tied to message role (`0` user,
  `1` assistant).
- **Temp bridge** – `TempConversation` / `TempMessage` remain the optimistic
  layer. IDs are generated on the client and reused when
  promoting so `@Query` merges deduplicate by ID without UI flicker.
- **Transport nuances** – `ServerBackedHistoryProvider` passes the cursor pair
  to REST queries and websocket handshakes, deduplicating responses by
  `(updatedAt, id)` before writing. `LocalHistoryProvider` simply republishes
  local changes and never advances the cursor.
- **Testing focus** – Reducer tests concentrate on the attach/reattach flow,
  `CancelID.history`, and cursor advancement based on server events. Storage
  integration tests cover promotions and the merged `@Query` rendering.

Linking the architecture and sync plans keeps responsibilities crisp: sessions
emit typed events, the history provider translates them into database edits, and
`StorageClient` preserves the single-writer guarantee while SwiftUI views
render from merged queries.

## Long-running effects & CancelID policy

The reducers that orchestrate providers and local processes routinely spin up
async tasks that can overlap—model listings, download streams, realtime server
subscriptions, and so on. Every long-running effect must therefore participate in
an explicit cancellation policy so duplicate `.start` calls, repeated refreshes,
or navigation-driven re-subscriptions do not leak work.

- **Always provide a `CancelID`.** Tasks that can be triggered multiple times
  must call `.cancellable(id:cancelInFlight:)` with a domain-scoped enum value and
  `cancelInFlight: true` when the new run should replace the old one.
- **Name by domain.** Use semantic cases like `.server`, `.ws`, `.llmList`,
  `.ttsDownload(modelId)`, or `.sttProbe(providerId)` to describe both the area of
  the app and why the work can overlap.
- **Lifecycle mirroring.** Stream subscriptions started from `.onAppear`,
  `.task(id:)`, or dedicated subscribe actions must be cancelled in the matching
  `.onDisappear`, `.cancel`, or parameter-change branch.
- **Singleton process guards.** Even when a feature only wants one active
  subscription for the entire app, continue to use a `CancelID` and maintain an
  `isSubscribed` flag (or similar) so the reducer can enforce the singleton
  contract and still participate in cancellation testing.

Template:

```swift
enum CancelID: Hashable {
  case server, ws, llmList
  case ttsDownload(ModelID)
}

case .start:
  state.status = .connecting
  return .run { send, deps in
    try await deps.serverRunner.start()
    for await event in deps.ws.events() {
      await send(._wsEvent(event))
    }
  }
  .cancellable(id: CancelID.ws, cancelInFlight: true)

case .stop:
  state.status = .idle
  return .merge(
    .cancel(id: CancelID.ws),
    .run { _, deps in await deps.serverRunner.stop() }
  )

case .listRequested:
  state.isLoading = true
  return .run { send, deps in
    let session = try await deps.sessions.llm()
    await send(.listResponse(try await session.listModels()))
  }
  .cancellable(id: CancelID.llmList, cancelInFlight: true)
```

Anti-patterns:

- ❌ Launching a subscription without a `CancelID`, which causes duplicate
  listeners and leaks.
- ❌ Accessing `state` from inside an effect; capture the necessary snapshot
  before starting async work to avoid concurrent mutations.
- ❌ Decorating IO-heavy dependencies with `@MainActor`. Restrict main actor work
  to UI-facing code and coordinators.

Tests should assert that re-issuing `.start` cancels the previous subscription,
that `.stop` triggers `.cancel(id:)` and stops delivering events, and that
parameter changes tear down the old `CancelID` before starting the new one.

## Realtime server lifecycle

`RealtimeServerFeature` fully replaces the deleted
`RealtimeServerConnectorCoordinator`. The reducer observes
`AppSettingsFeature` snapshots, derives the desired connection mode, and drives the
workflow directly through `RealtimeServerClient` while mirroring status
updates to `RealtimeServerConnectionClient`. This keeps cancellation discipline,
retry wiring, and progress reporting inside the feature instead of a helper
object, and the dedicated tests assert transition outcomes for both success and
failure flows. 【F:Valdis/Features/RealtimeServer/RealtimeServerFeature.swift†L1-L400】【F:ValdisTests/RealtimeServerFeatureTests.swift†L1-L420】

## Capability setup and selection

Provider setup (`CapabilitySetupFeature` and friends) and selection flows now emit
requests directly to the dependency clients described above. Progress indicators,
validation messages, and selection caches react to the typed response payloads
declared by each reducer, so downstream UI components do not depend on a shared
event DTO. The tests for these
reducers can substitute deterministic clients in place of live sessions or storage
writes, enabling fine-grained assertions on previously opaque behaviour.
`CapabilitySetupFeature` now sources provider lists via
`StorageProviderInstancesClient.list` and applies selection mutations with
`StorageSelectionClient.apply`, eliminating the view layer's dependency on the
global `Storage` container while keeping IO isolated inside reducer effects.

`ProviderDescriptor.connectionType` is the single source of truth for the transport
topology. Setup flows can branch on explicit values (`local`, `rest`, `webSocket`)
to decide whether to probe liveness, present `webSocket`-only affordances, or fall
back to offline UX without introducing capability-specific conditionals. Future
descriptor fields (retry policies, endpoint scopes) can extend the vocabulary while
keeping the rest of the codebase insulated from transport heuristics.

Always refer to `docs/codestyle.md` when evolving reducers or dependency surfaces.

## Chat dependency clients

Phase 1 of the chat migration introduces dedicated dependency clients that wrap the
v1 services' collaborators so reducers can adopt them without depending on
concrete storage or realtime types. `ChatRealtimeClient`, `ChatClockClient`,
`ConversationsClient`, `MessagesClient`, `ChatSettingsClient`, `ChatSelectionClient`,
and `ChatClient` expose the exact behaviours required by the existing
services while conforming to TCA's dependency model. The live implementations
bridge to `RealtimeAgentProtocol`, SwiftData repositories, the `AppSettingsFeature`
store, `SelectionContext`, and `SessionRegistry` so future reducers can share
the same transport and persistence logic via `DependencyValues`. `ChatClient`
now orchestrates inference directly through `SessionPolicy`, ensuring cancellation
discipline and stream hand-off without a workflow manager from the v1 stack in the middle.
【F:Valdis/Core/Dependencies/ChatRealtimeClient.swift†L1-L76】【F:Valdis/Core/Dependencies/ConversationsClient.swift†L1-L104】【F:Valdis/Core/Dependencies/ChatClient.swift†L1-L55】

### Session-coordinated inference reuse

`ChatRootFeature` resolves the active provider through `ChatSelectionClient` and
initialises runtime sessions via `SessionRegistry`. `ChatClient` uses the
same registry to coordinate inference requests, guaranteeing that a new
submission cancels any in-flight response and waits for the terminal
`response.cancelled` event before launching the next stream. Both
`ChatListFeature` and `ChatConversationFeature` depend on this client so they
share cancellation, buffering, and session lifecycle semantics without managing
transport details directly. When reconnections occur, the registry rehydrates
providers according to `SessionPolicy`, keeping history and runtime streams in
sync without leaking v1 cancel identifiers or workflow managers.

Incoming websocket messages now surface through `RealtimeEventEnvelope`, a tiny
type-erased container that records the event's `RealtimeEventType` alongside the
JSON payload used to decode strongly typed models inside the feature reducers.
By storing the raw payload data the reducers keep their actions equatable while
still working with domain-specific structs when handling each case. The codec
also wraps outbound events in the same `{ "type": ..., "payload": ... }`
envelope, so both the client and the embedded Vapor server exchange a consistent
shape that is trivial to extend without breaking existing decoders.

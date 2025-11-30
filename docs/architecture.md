# Orchestration layer (former “workflow”)

> **Status:** This document is being split into scoped notes under `docs/architecture/`. See:
> - `docs/architecture/inference.md` for the inference pipeline
> - `docs/architecture/sessions.md` for session infrastructure
> - `docs/architecture/history.md` for the history pipeline
> - `docs/architecture/setup.md` for provider setup & selection flows
>
> New architecture content should prefer those files; this page will be retired once the migration is complete.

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
- **Capability orchestration** – Setup reducers now talk to capability sessions exclusively
  through `SetupSessionsClient`, which is a thin adapter over
  `CapabilitySessionsClient` and the session policy layer. They subscribe to
  session state with `observe(_:, replayCurrent: true)` so the latest
  `SessionState` arrives immediately, then react to subsequent `SessionPhase`
  transitions to drive UI progress and validation. Streams are filtered by the
  active provider ID—updates for other instances clear local status to avoid
  stale “connected” indicators in multi-provider workspaces. Storage writes
  happen up front (base URL, secrets, selection) and the reducer waits for the
  session handshake to succeed or fail before marking the provider as valid.
  Errors flow straight from `SessionFailure.message`, eliminating the legacy
  probe runners. 【F:Valdis/Core/Dependencies/SetupSessionsClient.swift†L1-L108】【F:Valdis/Features/Setup/Capability/Providers/OllamaSetupFeature.swift†L24-L252】【F:Valdis/Features/Setup/Capability/Providers/ServerBackedSetupFeature.swift†L20-L352】
- **Realtime server coordination** – `RealtimeServerCoordinatorFeature` talks directly to
  `RealtimeServerRunner` via `RealtimeServerClient`. The coordinator
  used by SwiftUI no longer needs the runtime bridge and can stream status updates
  from the runner while remaining cancellable. All server runtime components that
  power this workflow (`RealtimeRoutes`, `RealtimeServer`, `RealtimeServerManager`,
  and the workflow runner itself) now live under `Valdis/ServerRuntime` to keep the
  Vapor-backed surface isolated from the client networking stack. 【F:Valdis/Features/WorkflowRoot/RealtimeServerCoordinatorFeature.swift†L1-L160】【F:Valdis/Features/RealtimeServer/RealtimeServerFeature.swift†L1-L260】【F:Valdis/ServerRuntime/RealtimeServerManager.swift†L1-L74】
- **Environment bootstrap** – `SelectionFeature` gates the root scene, bootstrapping selections via `SelectionBootstrapper` and streaming updates from `SelectionClient`. This keeps the initial seeding actor-isolated, removes view-layer environment objects, and ensures capability sessions update even when no SwiftUI scene is visible. 【F:Valdis/Features/Selection/SelectionFeature.swift†L1-L94】【F:Valdis/Core/Dependencies/SelectionClient.swift†L1-L188】【F:Valdis/ValdisApp.swift†L20-L210】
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
2. The reducer triggers the appropriate effect, leases the required capability via
   `CapabilitySessionsClient` (usually through `SetupSessionsClient` helpers), and performs the transport call.
3. Results stream back as reducer-defined response values so the rest of the feature
   can reuse its existing event-handling logic while still working purely through
   reducer actions.
4. Any persistence happens through `StorageClient`, which writes to SwiftData
   and updates derived caches such as `InstallableResourceRepo`.

This keeps the intent/response contract identical to the previous runtime while
making the orchestration testable with `TestStore`—effects can now be asserted
inline instead of having to stub a global actor.

## Capability sessions and workflow clients

`SetupSessionsClient` now instantiates capability sessions directly via the
v2 factories (`LlmCapabilityFactory`, `SttCapabilityFactory`, `TtsCapabilityFactory`)
on top of `CapabilitySessionsClient`. Each helper spins up the matching session actor,
waits for the domain event (`providerModelListResponse`,
`SttSessionEvent.modelSupportResponse`, `SttSessionEvent.transcription`,
`TtsSessionEvent.voiceListResponse`, or provisioning progress), and tears the actor
down once the result is delivered. The transcription payload carries a
`TranscriptionEvent` plus the `transcriptionID`, and it still rides on the
session’s `AsyncStream` with `SessionPolicy.eventBufferLimit` buffering so UI
consumers never bypass the registry to access raw WhisperKit callbacks. This
eliminates the legacy `SessionFactory` / `LLMProvider` stack while keeping
reducers free of transport state and preserving buffered event handling.
`SttSession` keeps track of every in-flight `transcriptionID`, removes them
when the capability emits `.finished`/`.error` payloads, and calls
`capability.endTranscribe` during teardown so abrupt disconnects cancel the
Whisper runtime before the session finishes its stream.

### LLM capability factory

`LlmCapabilityFactory.liveValue` маршрутизирует HTTP-дескрипторы Ollama в нативный
`OllamaLlmCapability`, а серверные дескрипторы создают `ServerBackedLlmCapability`
поверх выбранного транспорта. Legacy-мост удалён: фабрика больше не обращается к
`LLMProvider`, и fallback-веток на `LegacyLlmCapabilityAdapter` не осталось.
Тесты подтверждают, что HTTP- и серверные ветки испускают ожидаемую
последовательность событий и не дергают легаси-провайдеры.【F:Valdis/Core/v2/Dependencies/LlmSessionDependencies.swift†L10-L55】【F:Valdis/Core/v2/Capabilities/LlmCapabilityFactory.swift†L1-L88】【F:ValdisTests/v2/OllamaLlmCapabilityTests.swift†L1-L376】【F:ValdisTests/v2/Chat/ChatConversationFeatureTests.swift†L820-L1112】

> **Migration note:** the incremental rollout of the next-generation session stack
> is archived in [`docs/done/session-migration-plan.md`](tasks/done/session-migration-plan.md). That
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
- **`CapabilitySessionStateRegistry`** – an `actor` that shares capability session state by
  descriptor, reference-counts consumers, and tears down idle sessions.
- **Domain sessions** – `LlmSession`, `SttSession`, and `TtsSession` actors that
  execute commands and emit domain events.
- **Transport/execution layer** – `WebSocketConnection`, `RestConnection`, and
  `LocalExecutor` implementations that hide protocol details.
- **Server (optional)** – responds to commands, records its own history, and
  streams events to clients over the active transport.

### Provider snapshots & policies

`ProviderSnapshot` is the passport for a provider: kind, base URL, credentials,
`connectionType`, and an optional `endpointScope`. The connection type is explicit
(`.local` / `.rest` / `.webSocket`) so adapters can choose transports and reconnection
logic without additional metadata. The endpoint scope lives on `ProviderInstance`
(`.unknown` by default) and flows through the snapshot so future policy work can
distinguish fully local and remote runtimes without breaking storage. Features can
ignore the value until we start applying scoped retry or keep-alive rules.

Policy objects (`policy(for:)`) derive timeouts, backoff windows, and keep-alive
behaviour from the snapshot. `webSocket` sessions, for example, can opt into
aggressive liveness probing, while `rest` sessions restrict retries to idempotent work.

### Session observation semantics

`CapabilitySessionsClient.observe(_:)` now defaults to behaviour-stream
semantics: the first value is the currently cached `SessionState`, followed by
live updates. Reducers can opt into a cold stream with `replayCurrent: false`
when a fresh handshake is required, but setup flows rely on the default replay
to keep UI state in sync the moment the subscription starts. The
`SetupSessionsClient.observe(_:)` helper mirrors this API so feature code does
not touch the lower-level registry directly. 【F:Valdis/Core/v2/Dependencies/CapabilitySessionsClient.swift†L1-L104】【F:Valdis/Core/Dependencies/SetupSessionsClient.swift†L1-L56】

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
  others rely entirely on the client. `ProviderSnapshot` therefore derives a
  computed `conversationAuthority`:

  ```swift
  enum ConversationAuthority { case local, remote }
  extension ProviderSnapshot {
      var conversationAuthority: ConversationAuthority {
          kind == .serverBacked ? .remote : .local
      }
  }
  ```

- **LLM conversation facet** – Providers whose authority is `.remote` implement
  an optional `LlmConversationsFacet` (`createConversation(id:title:)` /
  `editConversation(id:title:)` / `deleteConversation(id:)`). Client-led providers
  supply a no-op facet so the
  reducer code path stays identical regardless of transport. The facet never
  writes to SwiftData directly—it issues commands, while `HistoryProvider` +
  `StorageClient` remain responsible for applying events. Factories hand
  reducers the correct facet implementation; reducers never downcast with
  `as?`. Facet calls must be idempotent so retries or reconnects remain safe.
  The adapter-level `switch` now branches on `providerKind`: `.serverBacked`
  snapshots resolve the real facet, whereas every other kind returns a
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
> [`Phase 3` section](tasks/done/session-migration-plan.md#phase-3--parallel-session-stack)
> for the checklist.

These facets ship alongside the capability protocols defined for Phase 3 of the
session migration plan (see
[`docs/done/session-migration-plan.md`](tasks/done/session-migration-plan.md)), keeping UI code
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

- **`webSocket`** – maintains a single shared link, monitors liveness, and retries
  with a fixed 1 s cadence so reconnects stay predictable for every capability.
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

> **Phase 1 status:** The `v2` stack exposes realtime transport data through
> `RealtimeEventEnvelope` and `RealtimeSessionEvent`, feeding typed
> `AsyncStream`s via `LlmSession.events()`. The earlier `ServerBacked*` envelope
> types served as a compatibility shim and have since been removed; unknown
> realtime payloads degrade to `.unknown` while logging, preserving forward
> compatibility.

### Storage model

Servers record their own history when applicable. Clients persist local history
exclusively by reacting to session events (with optimistic coalescing when
needed) through the storage client, preserving the single-writer rule.

The net effect is clear separation: features choreograph the *intent*, sessions
execute and report *progress*, the registry manages *lifecycle*, and transports
provide the plumbing.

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

`ProviderSnapshot.connectionType` is the single source of truth for the transport
topology. Setup flows can branch on explicit values (`local`, `rest`, `webSocket`)
to decide whether to probe liveness, present `webSocket`-only affordances, or fall
back to offline UX without introducing capability-specific conditionals. Future
descriptor fields (retry policies, endpoint scopes) can extend the vocabulary while
keeping the rest of the codebase insulated from transport heuristics.

Always refer to `docs/codestyle.md` when evolving reducers or dependency surfaces.

Setup diagnostics are no longer confined to the health overlay. `ChatAudioFeature`
subscribes to `SetupAggregator` snapshots and the `.observe(.stt)` session stream as
soon as the audio interaction view appears, so the chat UI surfaces “configure in
setup” or “unsupported provider” guardrails off the same canonical data the setup tabs
use. The reducer also resolves the active STT model (selection + default inventory) and
current TTS language via the shared `CapabilityStore`, preparing `WhisperTranscriber`
before streaming events and delegating the final transcript back into
`ChatConversationFeature`. At this stage every final Whisper event auto-sends immediately;
the stop/cancel controls simply abandon the pending transcript until we add a dedicated
review flow. 【F:Valdis/Features/Chat/Audio/ChatAudioFeature.swift†L1-L317】

## Chat dependency clients

Phase 1 of the chat migration introduces dedicated dependency clients that wrap the
v1 services' collaborators so reducers can adopt them without depending on
concrete storage or bespoke realtime adapters. `ChatClockClient`,
`ConversationsClient`, `ConversationCommandsClient`, `MessagesClient`,
`ChatSettingsClient`, and `ChatSelectionClient` expose the exact
behaviours required by the existing services while conforming to TCA's dependency
model. The live implementations bridge to `CapabilitySessionsClient`, SwiftData repositories,
the `AppSettingsFeature` store, the selection pipeline (`SelectionClient`), and
`CapabilitySessionStateRegistry` so future reducers can share the same transport and
persistence logic via `DependencyValues`. Server-backed submissions now run
entirely through `ServerBackedMessageFacet` + `InferenceSessionsClient`, so there
is no standalone chat coordinator sitting between reducers and capability sessions.
【F:Valdis/Core/v2/Conversations/ConversationCommandsClient.swift†L1-L78】【F:Valdis/Core/Dependencies/ConversationsClient.swift†L1-L104】

Stage E finished migrating the chat shell to these clients:
- `RealtimeObserverFeature` observes `CapabilitySessionsClient` state, attaches to the shared transport's event stream, and emits open/close + realtime envelopes without any direct agent surface in SwiftUI.【F:Valdis/Features/ChatRoot/RealtimeObserverFeature.swift†L1-L115】
- `HistoryPipelineClient` now rides on the shared LLM state via `CapabilitySessionsClient.observeHistory`, translating provider switches into `HistoryPipelineEvent.syncRequested` signals that `ChatRootFeature` handles in-process.【F:Valdis/Core/v2/History/HistoryPipeline.swift†L71-L195】【F:Valdis/Features/ChatRoot/ChatRootFeature.swift†L37-L155】
- Long-lived connections stay resident in `CapabilitySessionRegistry` itself; once SessionState became the single source of truth we removed the dedicated keep-alive client/reducer so providers now connect/disconnect solely through selection changes and registry resets.

`RealtimeObserverFeature` is the glue between that transport and the UI. It observes `.llm` session snapshots, treats provider/phase transitions as the authority, and whenever the session reaches `.connected` it leases the current `LlmSession` to call `transportConnection().events()` so the chat list and conversation reducers listen to the exact WebSocket the capability owns.【F:Valdis/Features/ChatRoot/RealtimeObserverFeature.swift†L55-L126】

`RealtimeRoutes` uses the same registry to serve WebSocket clients: it watches `.llm` session state, validates each inbound command against the active `SessionState`, and issues conversation/history commands by leasing the LLM session instead of spinning a parallel socket. Connection teardown now relies on the session-state stream itself — when `.llm` transitions to `.disconnecting` the participating facets observe that change and clear their per-connection bookkeeping, so the realtime server no longer maintains a disconnect-hook registry in front of them.【F:Valdis/ServerRuntime/RealtimeRoutes.swift†L5-L160】【F:Valdis/ServerRuntime/RealtimeRoutes.swift†L294-L335】

Integration coverage keeps this contract honest. `ValdisTests/v2/Root/ChatRootSessionCoordinatorTests.swift` assert that ChatRoot reacts to session transitions by replaying history/flush lifecycles on the shared connection, while `ValdisTests/RealtimeRoutesTests.swift` exercises the transport registry and command routing over capability-session leases.

Selection changes now flow through `SelectionClient`, an actor that observes `StorageSelectionClient`, resolves provider snapshots, and applies them to `CapabilitySessionsClient` while coordinating the required resets (`capabilitySessions.reset(.llm)`). `SelectionFeature` boots this client as part of the app shell, which means chat/history reducers always consume registry-backed state rather than SwiftUI shims. 【F:Valdis/Core/Dependencies/SelectionClient.swift†L1-L188】【F:Valdis/Features/Selection/SelectionFeature.swift†L1-L94】

### Session-coordinated inference reuse

`ChatRootFeature` resolves the active provider through `ChatSelectionClient` and
initialises runtime sessions via `CapabilitySessionStateRegistry`. Server-backed
requests are now launched by `ServerBackedMessageFacet`, which leases the active
`SessionState` from `InferenceSessionsClient`, issues the request, and tracks
observation tasks per response. Local requests take the same path through
`LocalMessageFacet` + `InferenceRunner`. Both chat reducers share cancellation,
buffering, and lifecycle semantics because the facets sit directly on top of the
capability session registry — a new submission cancels the prior stream via
`InferenceSessionsClient.cancelInference`, and reconnects simply replay the same
flush/history flow once `.llm` reports `.connected`.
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

### Selection-driven capability sessions

`CapabilitySessionRegistry` now owns the entire “selection → session” pipeline. At launch
the actor attaches to `StorageSelectionClient.observe(capability, replayCurrent: true)` and
`StorageProviderInstancesClient.observe(capability, replayCurrent: true)` for every capability.
Each `RoleSelectionRecord` is resolved to a `ProviderSnapshot?` inside the actor and immediately
passed to `ensureSession(for:)`, so switching or clearing a provider flows through the same code
paths that handle transport failures. There is no aggregated `CapabilitySessionSelection`
struct outside the registry and no extra SelectionClient actor to dedupe updates—the storage
stream is the single source of truth, and the registry reacts to every emission.

`SelectionFeature` still gates the root scene until the registry confirms it has replayed the
initial storage snapshots, ensuring that setup/chat reducers never run without a well-defined
selection (either a persisted provider or `nil`). Bootstrap failures bubble through the feature
so the shell can display retry UI, but once the observers are online they continue to run even
when SwiftUI scenes are backgrounded.

The root coordinator still treats provider flips as a hard reset for all LLM runtime
state: `.providerSelectionChanged` clears the shared `CapabilitySessionStateRegistry`,
resets the inference coordinator, and releases keep-alive leases so the next bootstrap
acquires fresh capability actors instead of reusing potentially poisoned instances from
the previous descriptor. Regression tests exercise those resets directly to guarantee
the DI surface—not feature-local wiring—owns reconnect semantics.【F:Valdis/Features/ChatRoot/ChatRootFeature.swift†L339-L470】【F:ValdisTests/v2/Root/ChatRootSessionCoordinatorTests.swift†L294-L352】

On the registry level, calling `CapabilitySessionRegistry.reset` now behaves as a
first-class reconnection hook: the next `withLlmLease` acquisition spins up a new
capability via the factory, proving that transient failures or intentional
teardowns do not strand downstream features without a replacement session.
Dedicated coverage keeps the reconnection contract explicit and protects the
registry from future refactors that might forget to recreate entries after a
reset.【F:Valdis/Core/v2/Sessions/CapabilitySessionRegistry.swift†L119-L170】【F:ValdisTests/v2/CapabilitySessionRegistryTests.swift†L118-L147】

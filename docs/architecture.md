# Workflow orchestration

Valdis no longer funnels capability work through the monolithic `WorkflowRuntime`
actor. Each reducer now collaborates with a focused dependency surface to perform
provider IO, persist selections, and coordinate embedded services. The result is a
pure-TCA architecture that keeps side effects explicit while preserving the
single-writer guarantees described in the earlier runtime design.

## Responsibilities

- **Single writer** – `WorkflowStorageClient` owns every mutation to SwiftData
  repositories. Reducers gather the desired edits and call the client, ensuring that
  writes remain serialised even though the work originates from multiple features.
  The live implementation wraps the existing `Storage` container so repositories and
  helper actors continue to enforce ordering. 【F:Valdis/Core/Dependencies/WorkflowStorageClients.swift†L1-L136】【F:Valdis/Features/Setup/LLM/Model/LLMSelectionFeature.swift†L206-L240】
- **Capability orchestration** – LLM, STT, and TTS reducers resolve provider sessions
  through `WorkflowSessionsClient`, perform network work, and emit the same
  `RuntimeEvent` payloads that previously came from the runtime. Because the logic now
  lives alongside UI state, progress and error handling stay local while persistence
  still routes through the storage client. 【F:Valdis/Features/Setup/Capability/Providers/OllamaSetupFeature.swift†L96-L193】【F:Valdis/Features/Setup/Steps/TTS/TTSSelectionFeature.swift†L180-L374】【F:Valdis/Features/Setup/Steps/STT/Whisper/WhisperSelectionFeature.swift†L198-L360】
  Features use `RuntimeEvent` strictly as an internal DTO, mapping each value onto their scoped actions before updating state.
- **Realtime server coordination** – `WorkflowRealtimeServerFeature` talks directly to
  `RealtimeServerWorkflowRunner` via `RealtimeServerWorkflowClient`. The coordinator
  used by SwiftUI no longer needs the runtime bridge and can stream status updates
  from the runner while remaining cancellable. 【F:Valdis/Features/WorkflowRoot/WorkflowRealtimeServerFeature.swift†L1-L160】【F:Valdis/Features/Realtime/RealtimeServerConnector.swift†L1-L240】
- **Environment bootstrap** – `SelectionContextProvider` now invokes
  `SelectionBootstrapper` directly, keeping the initial seeding step actor-isolated
  without routing through a global runtime. 【F:Valdis/Core/Presentation/SelectionContextProvider.swift†L17-L119】【F:Valdis/ValdisApp.swift†L300-L321】
- **Settings persistence** – `AppSettingsFeature` now depends on a lightweight
  `DefaultsClient` for `UserDefaults` IO. The client exposes synchronous getters,
  mutation closures, and `AsyncStream` observers so the reducer remains the
  single source of truth while reacting to changes written from other processes
  in the shared app-group suite. SwiftUI views bind directly to the
  `StoreOf<AppSettingsFeature>`, eliminating `@AppStorage` wrappers and keeping
  persistence side effects inside the reducer. Initial setup flows and the
  realtime connector derive their bindings from the store while dispatching
  mutations back through reducer actions. 【F:Valdis/Core/Dependencies/DefaultsClient.swift†L1-L116】【F:Valdis/Features/Settings/AppSettingsFeature.swift†L1-L194】【F:Valdis/Features/InitialSetup/Setup/InitialSetupView.swift†L5-L106】【F:Valdis/Features/Setup/Steps/Server/ServerSetupView.swift†L19-L220】【F:Valdis/Features/Realtime/RealtimeServerConnector.swift†L1-L120】【F:Valdis/Features/Setup/SetupTabsView.swift†L9-L96】

## Intent flow today

1. Reducers receive strongly typed actions (e.g. “refresh TTS voices”) from SwiftUI.
2. The reducer triggers the appropriate effect, resolves provider sessions via
   `WorkflowSessionsClient`, and performs the transport call.
3. Results stream back as `RuntimeEvent` values so the rest of the feature can reuse
   its existing event-handling logic while still working purely through reducer actions.
4. Any persistence happens through `WorkflowStorageClient`, which writes to SwiftData
   and updates derived caches such as `InstallableResourceRepo`.

This keeps the intent/response contract identical to the legacy runtime while
making the orchestration testable with `TestStore`—effects can now be asserted
inline instead of having to stub a global actor.

## Provider sessions and factories

`SessionFactory` remains the source of truth for constructing capability providers.
`WorkflowSessionsClient.live` wraps the factory and exposes capability-specific
session handles (`WorkflowLLMSession`, `WorkflowTTSSession`, `WorkflowSTTSession`).
Features call the lightweight closures on these handles to list models, probe
connections, or download resources. Because the sessions are still actors, they
preserve transport ordering and reuse while keeping TCA reducers free of transport
state. 【F:Valdis/Core/Dependencies/WorkflowSessionsClient.swift†L12-L150】【F:Valdis/Runtime/SessionFactory.swift†L1-L220】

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
credentials, and `connectionType`. The connection type is explicit (`webSocket`,
`rest`, or `local`), letting adapters choose transports and reconnection logic
without further metadata. Future retry, keep-alive, or endpoint-scoping fields
fit alongside the descriptor so the rest of the topology stays stable.

Policy objects (`policy(for:)`) derive timeouts, backoff windows, and keep-alive
behaviour from the descriptor. WebSocket sessions, for example, can opt into
aggressive liveness probing, while REST sessions restrict retries to
idempotent work.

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
2. The session picks the proper transport for the descriptor and executes the
   request.
3. Any server confirms work and pushes events (`created`, `delta`, `completed`,
   etc.).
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
(`created`/`delta`/`completed`/…). Features remain oblivious to transport
mechanics—they react to events and issue commands through their clients.

### Storage model

Servers record their own history when applicable. Clients persist local history
exclusively by reacting to session events (with optimistic coalescing when
needed) through the storage client, preserving the single-writer rule.

The net effect is clear separation: features choreograph the *intent*, sessions
execute and report *progress*, the registry manages *lifecycle*, and transports
provide the plumbing.

## LLM inference (high-level)

The LLM stack keeps features in charge of orchestration while sessions execute
the work and `WorkflowStorageClient` remains the single writer. Transport
details never leak into reducers, preserving a consistent API whether inference
runs locally, over REST, or via WebSocket.

### Ownership

- **Reducers** – orchestrate flows as effects (start/cancel/retry), maintain UI
  state, and assign `CancelID`s.
- **`LlmSession`** – executes commands according to `connectionType` and emits
  domain events (`connected`, `response.created`, `response.delta`,
  `response.completed` / `failed` / `cancelled`).
- **`WorkflowStorageClient`** – stays the single writer that persists history
  and reconciles optimistic records.

### Optimistic persistence

- Use `TempMessage` (LLM-only) in a local, non-iCloud SwiftData store.
- Create `TempMessage(.user)` when the user sends input and
  `TempMessage(.assistant)` when inference starts.
- Reconcile against engine/server events, promote to durable `Message`, and
  delete the temp record.
- Survives app restarts and enables deterministic retry after engine failures.

### Transport-agnostic event contract

- `connected` / `disconnected(error?)`
- `message.created` (optional if the client already authored the user message)
- `response.created` → `response.delta` (0…n) → `response.completed`
- `response.failed` / `response.cancelled`
- Sessions guarantee ordering per conversation and support resuming after
  reconnect.

### Cancellation & retries

- Reducers launch long-running effects with `CancelID`s so reissuing `start`
  automatically cancels the previous run.
- Sessions encapsulate retry policy per transport:
  - **WebSocket** – reconnect with backoff while keeping features unaware of
    transport churn.
  - **REST** – retry only idempotent calls.
  - **Local** – no network retries; `TempMessage` makes crash recovery
    deterministic.

### Algorithm placement

The flow remains implemented in TCA: reducers and their effects orchestrate the
entire inference lifecycle.

1. Create a `TempMessage(.user)` and dispatch a command to `LlmSession`.
2. Subscribe to `events()` with a `CancelID`.
3. On `response.created` / `delta` / `completed`, update UI state and persist via
   `WorkflowStorageClient`.
4. Reconcile temps, handle `failed` / `cancelled`, and expose retry affordances.

`LlmSession` stays UI-agnostic—it only executes commands and reports progress.
`SessionRegistry` manages lifecycle and sharing so features never touch
transports directly.

### Scope

`TempMessage` applies to LLM inference only. STT/TTS domains follow their own
flows and do not rely on this optimistic layer.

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

`RealtimeServerConnectorCoordinator` now depends on `RealtimeServerWorkflowClient`
instead of the removed runtime. It sends start/stop/reconfigure intents straight to
`RealtimeServerWorkflowRunner` and reacts to streamed status events to keep the UI
in sync. The coordinator retains the retry behaviour and cancellation guards from
its previous implementation while shedding the extra hop through the runtime actor.
【F:Valdis/Features/Realtime/RealtimeServerConnector.swift†L1-L240】

## Capability setup and selection

Provider setup (`CapabilitySetupFeature` and friends) and selection flows now emit
requests directly to the dependency clients described above. Progress indicators,
validation messages, and selection caches continue to react to `RuntimeEvent`
payloads that the features immediately wrap in their action enums, so downstream UI
components did not need to change. The tests for these
reducers can substitute deterministic clients in place of live sessions or storage
writes, enabling fine-grained assertions on previously opaque behaviour.
`CapabilitySetupFeature` now sources provider lists via
`WorkflowProviderInstancesClient.list` and applies selection mutations with
`WorkflowSelectionClient.apply`, eliminating the view layer's dependency on the
global `Storage` container while keeping IO isolated inside reducer effects.

`ProviderDescriptor.connectionType` is the single source of truth for the transport
topology. Setup flows can branch on explicit values (`local`, `rest`, `webSocket`)
to decide whether to probe liveness, present WebSocket-only affordances, or fall
back to offline UX without introducing capability-specific conditionals. Future
descriptor fields (retry policies, endpoint scopes) can extend the vocabulary while
keeping the rest of the codebase insulated from transport heuristics.

Always refer to `docs/codestyle.md` when evolving reducers or dependency surfaces.

## Chat dependency clients

Phase 1 of the chat migration introduces dedicated dependency clients that wrap the
legacy services' collaborators so reducers can adopt them without depending on
concrete storage or realtime types. `ChatRealtimeClient`, `ChatClockClient`,
`ConversationsClient`, `MessagesClient`, `ChatSettingsClient`, `ChatSelectionClient`,
and `ChatWorkflowClient` expose the exact behaviours required by the existing
services while conforming to TCA's dependency model. The live implementations
bridge to `RealtimeAgentProtocol`, SwiftData repositories, the `AppSettingsFeature`
store, `SelectionContext`, and `InferenceWorkflowManaging` so future reducers can share
the same transport and persistence logic via `DependencyValues`. 【F:Valdis/Core/Dependencies/ChatRealtimeClient.swift†L1-L76】【F:Valdis/Core/Dependencies/ConversationsClient.swift†L1-L104】【F:Valdis/Core/Dependencies/ChatWorkflowClient.swift†L1-L55】

### Provider session façade reuse

`ChatRootFeature` resolves the active provider through `ChatSelectionClient` and
then requests a transport-aware façade (via
`ChatWorkflowClient.providerSessions()`). The façade vends
`ChatWorkflowProviderSession` handles for any
`InferenceWorkflowTransport`, caching realtime directory streams, conversation
history channels, or offline polling contexts so downstream reducers reuse the
existing handshake rather than negotiating their own. Both `ChatListFeature` and
`ChatConversationFeature` read the façade from dependencies, allowing them to
share subscriptions while still observing the cancellation and lifecycle rules
defined earlier in this document. When a transport demands separate channels,
the façade should vend typed factory methods (e.g.
`makeDirectoryStream()` / `conversationStream(conversationId:)`) while carrying
the capability lease state needed to keep reconnect logic consistent with the
rest of the capability-session guidance.

Incoming websocket messages now surface through `RealtimeEventEnvelope`, a tiny
type-erased container that records the event's `RealtimeEventType` alongside the
JSON payload used to decode strongly typed models inside the feature reducers.
By storing the raw payload data the reducers keep their actions equatable while
still working with domain-specific structs when handling each case. The codec
also wraps outbound events in the same `{ "type": ..., "payload": ... }`
envelope, so both the client and the embedded Vapor server exchange a consistent
shape that is trivial to extend without breaking existing decoders.

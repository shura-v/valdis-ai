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

Always refer to `docs/codestyle.md` when evolving reducers or dependency surfaces.

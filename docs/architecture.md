# Workflow Runtime Overview

`WorkflowRuntime` is the long-lived TCA-based runtime that orchestrates every capability workflow in the app. It owns the state machines that translate UI intents into concrete side-effects, dispatches transport calls to the active provider, and serialises all writes to the local database. This document captures how the runtime is put together today and where it is headed next.

## Responsibilities

- **Single writer** – `WorkflowRuntime` is the only actor that mutates persistence. Reducers emit `AppIntent` values, the runtime routes each intent to the appropriate capability handler, and then performs the necessary writes through the repositories bundled in `Storage`. This guarantees ordering and prevents UI features from racing on the same entities. The dependency hub is incidental—`Storage` currently aggregates repositories and factories, but the runtime remains the singular author even as that container evolves. 【F:Valdis/Runtime/WorkflowRuntime.swift†L9-L200】
- **Capability hub** – LLM, STT, TTS, and future workflows all enter through the same `run(_:)` surface. Each intent family is mapped to dedicated handlers that coordinate provider transports, update caches, and emit `RuntimeEvent`s back to the reducers. 【F:Valdis/Runtime/WorkflowRuntime.swift†L15-L210】
- **Realtime server conductor** – `WorkflowRuntime` brokers all embedded server operations through `RealtimeServerWorkflowRunner`. Features emit `AppIntent.server` values, the runtime forwards them to the runner, and the runner starts/stops/reconfigures the Vapor process while yielding status updates as `RuntimeEvent.realtimeServerStatus`. UI coordinators and TCA reducers consume those updates to keep their connection indicators in sync with the single source of truth. 【F:Valdis/Runtime/WorkflowRuntime.swift†L15-L210】【F:Valdis/Runtime/RealtimeServerWorkflowRunner.swift†L1-L170】
- **Environment bootstrap** – UI bootstrapping now issues an `AppIntent.initEnvironment(.bootstrapSelections)` and lets the runtime seed provider selections instead of mutating persistence directly from SwiftUI. This keeps initialization consistent with other workflow intents and preserves the single-writer guarantee. 【F:Valdis/Core/Presentation/SelectionContextProvider.swift†L17-L119】【F:Valdis/Runtime/WorkflowRuntime.swift†L15-L194】
- **LangGraph ready** – the runtime is the place where upcoming LangGraph runs will execute. By funnelling every effectful workflow through this actor we can swap specific handlers for LangGraph-powered implementations without touching the surrounding features.

## Intent flow

1. Features build strongly typed `AppIntent` payloads that represent user actions or background work (e.g. listing models, downloading voices, probing a provider). 【F:Valdis/Features/Selection/TTS/TTSSelectionFeature.swift†L206-L320】
2. `WorkflowRuntime` dispatches the payload to the relevant capability handler and starts executing it inside an `AsyncStream`. 【F:Valdis/Runtime/WorkflowRuntime.swift†L18-L114】
3. Handlers orchestrate the active provider transport, persist mutations, and yield `RuntimeEvent`s describing progress and results. 【F:Valdis/Runtime/WorkflowRuntime.swift†L115-L194】
4. Reducers consume the events to keep ephemeral UI state in sync with the canonical data written by the runtime.

## Sessions own providers

Providers (`LLMProvider`, `STTProvider`, `TTSProvider`) remain the capability-facing interfaces, but they are no longer created directly by `WorkflowRuntime`. Instead, the runtime requests the appropriate provider session from `SessionFactory`, and that session constructs and owns the transport alongside selection metadata. The runtime stays focused on intent orchestration and persistence while the session turns capability calls into transport work. 【F:Valdis/Runtime/WorkflowRuntime.swift†L132-L462】【F:Valdis/Runtime/SessionFactory.swift†L1-L200】

### Provider sessions

Sessions are now the primary façade the runtime collaborates with. Each session encapsulates the underlying transport state (websocket, HTTP client, local process bridge), constructs the provider implementations that conform to capability protocols such as `LLMProvider`, and exposes those interfaces back to the runtime. Because sessions vend ready-to-use providers, capability handlers stay transport-agnostic while sessions centralise retries, buffering, and recovery policies. The setup health workflow follows the same contract: both the runtime and the health runner resolve LLM providers through `SessionFactory` and discard the session after each check. 【F:Valdis/Runtime/WorkflowRuntime.swift†L132-L462】【F:Valdis/Runtime/SessionFactory.swift†L1-L200】【F:Valdis/Features/Setup/Health/SetupHealthWorkflowRunner.swift†L1-L260】

### Session factory

`SessionFactory` is a runtime-scoped actor that converts persisted selections into live provider sessions. It watches the `RoleSelection` and `ProviderInstance` repositories and builds lightweight `ProviderSession` actors that wrap the concrete transport alongside selection metadata. Each call to `get(_:)` resolves against the latest database snapshot (or an explicit override) so workflows always honour the current configuration while keeping provider construction out of feature code. Capability handlers stay within the façade exposed by the session—calling methods such as `listModels()`, `probeConnection()`, or `download(...)`—so transport policies remain centralised. 【F:Valdis/Runtime/SessionFactory.swift†L1-L220】【F:Valdis/Runtime/WorkflowRuntime.swift†L200-L760】

### Runtime ↔ Session contract

- `WorkflowRuntime` resolves an intent and requests the appropriate session profile (setup, history sync, conversation, etc.).
- The session spins up or reuses its transport client (e.g. `RealtimeAgent`), constructs capability providers, and exposes protocol-conforming handles back to the runtime.
- Capability handlers invoke the provider interfaces while the session serialises transport work, handles retries, and emits results back to the runtime as intents.
- The runtime persists outcomes and remains the single writer, ensuring sessions never mutate storage directly.

For server-backed transports the session manages the websocket lifecycle, retry/backoff policy, buffering, and reconnection awareness. It hides `RealtimeAgent` (or another transport client) behind a higher-level API so capability code can issue domain commands while the session serialises access and applies recovery policies. Local transports (e.g. Ollama) use the same contract with a lighter session implementation that still centralises retries, queuing, throttling, and observability.

### Realtime server orchestration

`RealtimeServerWorkflowRunner` lives alongside the rest of the runtime actors and now owns the lifecycle of the embedded Vapor server. The runner receives `ServerAppIntent` values from `WorkflowRuntime`, toggles `AppSettings` to persist whether the local server is enabled (and which port it should bind to), restarts or shuts down `RealtimeServerManager`, and emits strongly-typed status payloads (`RealtimeServerWorkflowStatus`). Coordinators such as `RealtimeServerConnectorCoordinator` listen for `RuntimeEvent.realtimeServerStatus` events to update `RealtimeServerConnectionContext`, ensuring retry logic, progress indicators, and error messages stay wired to the single writer. 【F:Valdis/Runtime/RealtimeServerWorkflowRunner.swift†L1-L170】【F:Valdis/Features/Realtime/RealtimeServerConnector.swift†L1-L320】

All consumers depend on `RealtimeAgentProtocol` so they stay insulated from the concrete transport implementation. The live client conforms to the protocol, and a no-op `RealtimeAgentStub` keeps features from crashing in environments where realtime is unavailable.

Because sessions are independent actors, multiple lifecycles can coexist—long-lived history sync, per-conversation interactions, background maintenance—without violating the single-writer rule. Each session feeds its results back into `WorkflowRuntime` as intents, keeping persistence updates serialised while letting transport behaviour vary per session profile.

## History synchronisation

Realtime history (new chats, incoming messages, status updates) still relies on a long-lived listener, but that listener no longer writes directly to persistence. Instead, it translates each realtime event into an `AppIntent` and queues it through `WorkflowRuntime`, keeping the runtime the single writer while allowing history updates to trigger follow-up work in the active graph.

Existing services such as `ChatConversationService` already manage subscriptions via `RealtimeAgent`. By hardening them into a dedicated history runtime we gain:

- **Single-writer integrity** – every mutation travels through `WorkflowRuntime`, whether it originates from user interaction or from the server’s realtime feed.
- **Graph awareness** – history events become intents; when a new message arrives, the runtime can wake the corresponding workflow (or LangGraph run in the future) with full context instead of merely patching the cache.
- **Separation of concerns** – the history runtime listens and queues intents, while `WorkflowRuntime` owns ordering, persistence, and event emission back to features.

Both runtimes communicate exclusively through intents and `Storage`, so they can collaborate without leaking implementation details into TCA features.

## Roadmap

- **LangGraph integration** – replace selected handlers with LangGraph runs while preserving the same intent/event contract.
- **Unified provider transports** – migrate server-backed providers so that every capability uses transport-first providers invoked by the runtime.
- **Realtime UI freeze** – introduce a stub `RealtimeAgentStub` that stays in disconnected state to freeze MainView and descendants (state: done)
- **Dedicated history runtime** – package existing realtime services into a single actor that mirrors the storage that `WorkflowRuntime` updates, making the subscription story explicit in the architecture docs.
- **Dependency container shake-out** – dissolve or partition `Storage` once provider construction and repository ownership are clarified, keeping `WorkflowRuntime` the exclusive writer while shrinking the global container.

Always refer to docs/codestyle.md when refactoring.

## Root navigation

`RootFeature` is the TCA entry point that replaces the ad-hoc `AppRouter`. It derives the active screen from `AppSettings`,
observes changes inside the reducer, and exposes intent-style actions for welcome, setup, and main transitions. `RootView`
consumes the store directly, eliminating the navigation stack chrome on welcome and main while letting the setup flow drive
its own arrow controls. 【F:Valdis/Features/Root/RootFeature.swift†L1-L132】【F:Valdis/Features/Root/RootView.swift†L1-L23】

## Setup health workflow

The setup overlay that runs provider and model diagnostics now rides on a dedicated TCA feature backed by `SetupHealthWorkflowRunner`. The reducer (`SetupHealthCheckFeature`) drives UI state, while the runner performs sequential checks against the current selection and `AppSettings`, yielding `SetupHealthWorkflowEvent` values back through the dependency client. This keeps the UI free of ad-hoc `ObservableObject` view models and aligns the health check with the rest of the workflow-driven architecture. 【F:Valdis/Features/Setup/Health/SetupHealthCheckFeature.swift†L1-L114】【F:Valdis/Features/Setup/Health/SetupHealthWorkflowRunner.swift†L1-L187】

## Capability setup orchestration

`CapabilitySetupFeature` unifies the provider and resource configuration flow across LLM, STT, and TTS. The parent feature switches between provider-kind subfeatures—`OllamaSetupFeature`, `ServerBackedSetupFeature`, `AppleProviderSetupFeature`, `WhisperProviderSetupFeature`—and bridges into the existing resource selectors housed in `CapabilitySelectionFeature`. The single SwiftUI surface (`CapabilitySetupView`) renders consistent provider selection, provider configuration, and resource configuration sections regardless of capability, keeping validation logic localized to the provider-specific reducers while the view gates resource setup on those validations. 【F:Valdis/Features/Setup/Capability/CapabilitySetupFeature.swift†L1-L168】【F:Valdis/Features/Setup/Capability/CapabilitySetupView.swift†L1-L333】

## WorkflowRuntime migration roadmap

See `docs/workflowruntime-migration-plan.md` for the staged plan to fold the
actor-based runtime into a TCA root reducer. The migration introduces a dedicated
`StorageWriter` client to uphold the single-writer guarantee, standardises
request lifecycles around `.request/.response/.failed(.progress)` actions, and
routes cross-feature coordination through explicit delegate cases handled in the
root reducer.

### Workflow root scaffolding (Phase 1 status)

`WorkflowRootFeature` now compiles with placeholder reducers for each capability
family, caches the latest runtime delegate payloads, and bridges legacy
`WorkflowRuntime` streams through `WorkflowLegacyBridgeFeature`. The bridge feeds
progress and error updates to every child reducer while routing capability
events to the appropriate placeholder so follow-up phases can replace the actor
incrementally without reshaping the root signature. 【F:Valdis/Features/WorkflowRoot/WorkflowRootFeature.swift†L1-L83】【F:Valdis/Features/WorkflowRoot/WorkflowRootPlaceholders.swift†L1-L297】

### Settings reducer pilot

`WorkflowSettingsFeature` is the first production reducer scoped under the
workflow root. It centralises `AppSettings` mutations such as toggling
`isFirstLaunch` or marking the initial setup flow as complete, exposes standard
request/response actions keyed by intent instance IDs, and emits delegate
payloads back to the root so navigation and bootstrap features can react without
touching the settings store directly. Progress and failure events reuse the same
`WorkflowProgressEvent`/`WorkflowErrorEvent` routing that powers the other
capability placeholders, making the settings pilot a template for subsequent
runtime migrations. 【F:Valdis/Features/WorkflowRoot/WorkflowSettingsFeature.swift†L1-L140】【F:Valdis/Features/WorkflowRoot/WorkflowRootFeature.swift†L1-L132】

### Phase 0 scaffolding

- `docs/workflowruntime-inventory.md` enumerates every `AppIntent` that
  `WorkflowRuntime` handles today together with the dependencies it touches and
  the `RuntimeEvent` payloads it emits. Keep this table up to date while
  migrating handlers so that follow-up phases remain mechanical.
- `WorkflowRootFeature` under `Valdis/Features/WorkflowRoot/` defines the shared
  state/action layout for the upcoming reducer tree. Each capability is already
  represented by a placeholder reducer so migrated handlers can slot into place
  without reshaping the root signature.
- New dependency clients (`WorkflowSessionsClient`, `WorkflowStorageClient`,
  `SelectionBootstrapperClient`, `WorkflowSecretsClient`,
  `AppleTTSVoicesClient`, `RealtimeServerWorkflowClient`) capture the runtime’s
  collaborators without changing behaviour. Later phases will provide live
  implementations that wrap the existing actors and repositories.
- Prefix scaffolding types with `Workflow` only while they remain placeholders.
  New production reducers and dependencies created during the migration should
  ship without the prefix so the naming matches the eventual root tree.
- `WorkflowRuntimeInventory.snapshot` provides a typed view of the same
  inventory, enabling tests or tooling to assert coverage as we move work out of
  the actor.

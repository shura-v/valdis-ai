# WorkflowRuntime → RootFeature Migration Plan

## Goal
Replace the actor-based `WorkflowRuntime` with a composable root reducer that
coordinates capability features through TCA scoping. The resulting `Root` (or
`WorkflowRootFeature`) reducer should expose nested feature state/actions and
route cross-feature communication through delegate actions, matching the shape
below:

```swift
@Reducer
struct Root {
    struct State {
        var feature1 = Feature1.State()
        var feature2 = Feature2.State()
    }
    enum Action {
        case feature1(Feature1.Action)
        case feature2(Feature2.Action)
    }

    var body: some ReducerOf<Self> {
        Scope(state: \.feature1, action: \.feature1) { Feature1() }
        Scope(state: \.feature2, action: \.feature2) { Feature2() }

        Reduce { state, action in
            switch action {
            case .feature1(.didChange(let payload)):
                return .send(.feature2(.apply(payload)))
            default:
                return .none
            }
        }
    }
}
```

## Context snapshot
- `WorkflowRuntime` owns orchestration for every `AppIntent`, serialises writes
  into `Storage`, and exposes dependency clients (e.g. `WorkflowRuntimeClient`)
  that features use to request work. 【F:Valdis/Runtime/WorkflowRuntime.swift†L9-L200】【F:Valdis/Core/Dependencies/WorkflowRuntimeClient.swift†L1-L34】
- The SwiftUI entry point (`ValdisApp`) constructs `WorkflowRuntime` alongside
  multiple feature stores that depend on the runtime client. 【F:Valdis/ValdisApp.swift†L12-L170】
- Architecture documentation positions `WorkflowRuntime` as the single writer
  and capability hub; the migration must preserve those guarantees inside the
  reducer tree. 【F:docs/architecture.md†L1-L120】

## Migration principles
1. **Single writer = one client** – Persistence still flows through a single
   dependency. Introduce a dedicated `StorageWriter` actor that wraps the write
   surface and expose it via a `StorageClient` dependency:

   ```swift
   actor StorageWriter {
       func write(_ change: Change) async throws { /* SwiftData */ }
   }

   struct StorageClient {
       var write: @Sendable (Change) async throws -> Void
   }
   ```

   Every process feature calls `@Dependency(\.storageWriter)` and funnels
   mutations through the client to preserve serialization.
2. **Unified request lifecycle** – Each handler adopts the
   `.request → .response | .failed | (optional) .progress` naming scheme. This
   keeps tests predictable and gives every effect a standard set of follow-up
   actions.
3. **Effects own coordination** – Intents turn into reducer actions, effects do
   the IO through dependency clients, and any cross-feature coordination is
   expressed as delegate actions handled by the root reducer.
4. **Cancel IDs per domain** – Long-running effects (websockets, downloads,
   polling) must use `Effect.cancellable(id:cancelInFlight:)` with stable IDs per
   capability family to prevent duplicate work when two screens request the same
   workflow.
5. **Delegate wiring is explicit** – Delegate action enums (e.g.
   `LLMFeature.Action.delegate`) are routed through the root reducer with clear
   case names such as `.delegate(.didChange(payload))` → `.send(.feature(.apply(payload)))`.
6. **Incremental rollout** – Stand up the root reducer skeleton first, then port
   capabilities one by one while a thin legacy adapter keeps unmigrated intents
   alive. Each phase should compile independently and leave the runtime actor as
   the final component to delete.

## Phased plan

### Phase 0 – Inventory & shared types
1. Catalogue every `AppIntent` and the dependency calls each handler performs.
2. Identify shared state that currently lives outside reducers (e.g.
   `SelectionBootstrapper`, session resolution helpers) and decide whether it
   becomes reducer state, dependency, or inline effect.
3. Define delegate action enums for cross-feature messaging (e.g.
   `.llm(.delegate(.modelsUpdated(payload)))`) that the root will pattern match.
4. Prefer future-facing names without the `Workflow` prefix when introducing
   new entities. Temporary scaffolding in Phase 0 keeps the prefix to
   distinguish placeholders from production implementations, but as soon as a
   reducer or dependency graduates into the real feature tree it should drop
   the prefix.
5. Add the migration roadmap to `docs/architecture.md` and keep
   `docs/codestyle.md` reference for TCA conventions (already in place).

### Phase 1 – Root reducer scaffolding
This phase creates the reducer tree that will eventually replace
`WorkflowRuntime`. The outcome should be a compiling root reducer with empty
child domains and a legacy bridge so existing features continue to run on the
actor. Lean on the architectural overview for guarantees the runtime must keep
single-writer semantics and capability orchestration intact. 【F:docs/architecture.md†L1-L120】

1. **Shape the root state from the inventory.**
   - Add `WorkflowRootFeature` under `Valdis/Features/WorkflowRoot/` (or extend
     `RootFeature` if navigation and runtime state live together).
   - Create nested state structs that mirror the intent families enumerated in
     `docs/workflowruntime-inventory.md`: environment bootstrap, LLM, TTS, STT,
     and realtime server orchestration. Each child may start with placeholder
     properties (`var status: Status = .idle`) so reducers can compile before
     they gain real logic. 【F:docs/workflowruntime-inventory.md†L9-L89】
   - Keep placeholder types prefixed with `Workflow` to match the Phase 0
     guidance; remove the prefix only when a domain is fully migrated.
2. **Mirror actions and delegates.**
   - Define a root action enum with cases for every child reducer plus
     top-level lifecycle hooks such as `.start` and `.delegate(DelegateAction)`.
     Each child case should wrap the corresponding action enum (`case llm(WorkflowLLMFeature.Action)` etc.).
   - Introduce a nested `DelegateAction` enum that covers cross-domain events
     the actor used to signal via `RuntimeEvent` (e.g.
     `.llmModelsListed(models)`), allowing the root reducer to forward updates
     explicitly instead of relying on shared streams.
   - Stub child reducers with minimal action enums that include the standard
     request/response/failure lifecycle outlined earlier in this document.
3. **Wire scopes and placeholder reducers.**
   - In the root reducer body, `Scope` each child state/action pair to a
     temporary reducer that simply stores intents and emits delegates. Include a
     `Reduce` block that listens for delegate cases and forwards them to the
     relevant sibling (`.delegate(.llmModelsListed(let models))` should send an
     action to the TTS selector, for example). Even if the follow-up work is
     `return .none` for now, land the plumbing so later phases only have to fill
     in effect logic.
   - Add cancellable IDs for long-lived workflows (`CancelID.llm`,
     `CancelID.realtimeServer`) to establish the naming convention before real
     effects arrive.
4. **Expose dependencies via clients.**
   - Register dependency clients for storage, session factory, realtime server
     runner, and any other collaborators listed in the inventory tables. Use the
     same signatures the actor currently calls so we can plug existing
     implementations behind them. Mark long-lived clients (storage writer,
     realtime server) as `@unchecked Sendable` wrappers only after confirming
     they satisfy the single-writer rule documented in
     `docs/architecture.md`. 【F:docs/architecture.md†L7-L57】
   - Provide stub live values that forward to `WorkflowRuntime` for now; tests
     can inject failing placeholders to ensure reducers never talk to global
     singletons.
5. **Bridge unmigrated intents through a legacy adapter.**
   - Add a `LegacyWorkflowAdapterFeature` child reducer whose state stores the
     outstanding request (e.g. `AppIntent?`) and whose actions wrap the actor’s
     completion callbacks. The reducer should:
       1. Accept `.run(AppIntent)` actions from features.
       2. Call the actor via `WorkflowRuntimeClient` inside an effect.
       3. Emit `.completed(Result<RuntimeEvent, Error>)` actions that feed back
          into the root reducer so delegate routing can remain centralized.
   - Route every unmigrated feature through the adapter by scoping its store to
     the legacy reducer. This lets us land the root structure without deleting
     the actor, keeping behaviour unchanged while giving Phase 2 a concrete home
     for the first migrated domain.

### Phase 2 – SettingsFeature (pilot)
1. Port the settings-related intents first—they touch storage but have limited
   cross-feature coordination, making them the safest proving ground.
2. Route Settings delegate actions through the root with explicit case names so
   other features (e.g. bootstrap) can react.
3. Add reducer tests using the request/response helper to lock in the pattern.

`WorkflowSettingsFeature` now implements this pilot by funnelling first-launch
and setup-complete toggles through request/response actions, emitting delegate
payloads back to `WorkflowRootFeature`, and covering the behaviour with focused
unit tests. 【F:Valdis/Features/WorkflowRoot/WorkflowSettingsFeature.swift†L1-L140】【F:Valdis/Features/WorkflowRoot/WorkflowRootFeature.swift†L1-L132】【F:ValdisTests/WorkflowSettingsFeatureTests.swift†L1-L94】

### Phase 3 – Capability families
Migrate one intent family at a time: LLM → TTS → STT (or whichever order matches
current priorities).
1. Model state mirroring the runtime’s transient context (`isLoading`, active
   selections, progress flags).
2. Translate each intent handler into reducer actions/effects using the unified
   naming scheme (e.g. `.listRequested` → `.listResponse`/`.listFailed`).
3. Move shared helpers (e.g. `resolveLLMSession`) into reusable dependencies or
   static helper methods scoped to the reducer module.
4. Replace runtime-level callbacks with delegate actions that mutate state
   directly. Effects should emit progress/response actions instead of relying on
   shared streams.
5. Update every feature using `WorkflowRuntimeClient.run(.llm(...))` to send the
   new TCA action instead.
6. Delete migrated handlers from the actor and assert via tests that reducers
   still serialize persistence writes through `StorageWriter`.

### Phase 4 – Realtime server reducer
1. Port `handle(serverIntent:)` into a reducer that talks directly to
   `RealtimeServerWorkflowRunner` via dependencies.
2. Surface server status updates as delegate actions (e.g.
   `.delegate(.statusChanged(...))`) so parent features can react (e.g. update
   UI contexts).
3. Use a stable `CancelID.server` (or similar) for websocket lifetimes to avoid
   duplicate connections when multiple screens observe the server.

`WorkflowRealtimeServerFeature` now fulfills this phase. The reducer drives
`RealtimeServerWorkflowRunner` through the `RealtimeServerWorkflowClient`,
translates stream events into delegate payloads, and publishes failures via the
shared `WorkflowErrorEvent` channel. Focused tests cover both successful and
failing start flows to lock in the request/response wiring.

### Phase 5 – Decommission actor & clients
1. Remove the remaining `WorkflowRuntime` actor once all callers dispatch TCA
   actions.
2. Delete `WorkflowRuntimeClient` and replace dependency lookups with store
   scoping or direct dependencies.
3. Simplify `ValdisApp` bootstrapping: create a single root store that embeds
   navigation (`RootFeature`) and workflow reducers.
4. Update documentation (`docs/architecture.md`, `docs/workflow.md`, `docs/session.md`) to reflect
   the new root-driven architecture.

### Phase 6 – Validation
1. Port existing integration tests to reducer tests where feasible (e.g.
   verifying progress actions, persistence writes, server status updates).
2. Add regression coverage for delegate routing—ensure cross-feature messaging
   triggers expected follow-up actions.
3. Conduct manual QA of setup flows, realtime server toggles, and capability
   selectors on macOS + iOS targets.
4. Benchmark initialization times to confirm no regressions from removing the
   actor indirection.

## Action/effect template and helpers

Adopt a canonical template for request lifecycles and cancellable long-running
effects.

```swift
enum LLMAction {
    case listRequested
    case listResponse([Model])
    case listFailed(String)
    case listProgress(Double)
}

case .listRequested:
    state.isLoading = true
    return .run { send, deps in
        do {
            let session = try await deps.sessions.llm()
            let models = try await session.listModels()
            await send(.listResponse(models))
        } catch {
            await send(.listFailed(error.localizedDescription))
        }
    }

case .start:
    state.status = .connecting
    return .run { send, deps in
        try await deps.ws.start()
        for await msg in deps.ws.events() {
            await send(.socketEvent(msg))
        }
    }
    .cancellable(id: CancelID.ws, cancelInFlight: true)
```

Add a reusable test helper to assert the pattern without duplicating boilerplate:

```swift
func assertRequestResponse<Feature>(
    _ store: TestStoreOf<Feature>,
    request: Feature.Action,
    response: Feature.Action,
    mutate: (inout Feature.State) -> Void
) async rethrows {
    await store.send(request) { mutate(&$0) }
    await store.receive(response)
}
```

## Delegate routing example

Root reducer cases should spell out delegate hops clearly:

```swift
switch action {
case .feature1(.delegate(.didChange(let payload))):
    return .send(.feature2(.apply(payload)))
default:
    return .none
}
```

## Red flags to monitor

- Duplicate subscriptions when two screens observe the same feed – mitigate with
  domain-specific `CancelID`s plus `isSubscribed` flags in state.
- Mixing navigation/UI state with domain reducers – keep navigation local to the
  screen feature and limit shared state to domain facts.
- Marking IO dependencies as `@MainActor` – keep storage and transport clients
  off the main actor to avoid blocking the UI thread.

## Risk mitigation
- **Effect explosion** – Break migrations into small PRs per capability. Keep a
  temporary adapter reducer that forwards actions to the actor to maintain
  functionality while porting.
- **Concurrency regressions** – Leverage Swift 6 `Sendable` checking and consider
  an `ActorIsolated` wrapper for shared storage dependencies to maintain the
  single writer property.
- **Dependency churn** – Stabilize session factory APIs before porting; introduce
  feature-specific dependency interfaces so reducers do not depend on large
  bundles like `Storage` directly.

## Deliverables checklist
- [ ] Root reducer scaffolding landed with `LegacyAdapterFeature` in place.
- [ ] SettingsFeature migrated and routed through delegate actions.
- [ ] LLM, STT, and TTS reducers migrated with request/response patterns and
      domain `CancelID`s.
- [ ] Realtime server reducer migrated with cancellable websocket management.
- [ ] Actor + client removed; documentation updated accordingly.
- [ ] Test suite (including the request/response helper) covers new reducers and
      critical workflows.

Keep the plan synchronized with `docs/architecture.md` as phases complete.

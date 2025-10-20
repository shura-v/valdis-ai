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
1. **Single writer remains** – Persistence mutations stay in one place. The root
   reducer will host effectful dependencies (repositories, sessions, server
   runner) and expose helper reducers for each capability. Effects must still
   funnel through a single serialized executor (likely an `ActorIsolated`
   dependency or `Dependency` wrappers) to avoid concurrent writes.
2. **Intents become actions** – Each `AppIntent` family maps to a child action
   namespace (`LLMFeature.Action`, `STTFeature.Action`, etc.). Follow-up work is
   expressed as reducer effects that emit new actions (`.response`, `.failed`,
   `.progress`). Cross-feature coordination happens through delegate actions
   handled by the root reducer.
3. **Dependency clients stay for IO** – Where features previously invoked
   `WorkflowRuntimeClient`, they now dispatch actions whose effects call the
   same underlying dependencies (sessions, repositories, runners). Effects
   remain the only place that touches IO.
4. **Incremental rollout** – Introduce the root reducer skeleton and convert one
   capability at a time, wiring the rest through temporary adapter actions. This
   keeps the app compiling between steps and isolates regressions.

## Phased plan

### Phase 0 – Inventory & shared types
1. Catalogue every `AppIntent` and the dependency calls each handler performs.
2. Identify shared state that currently lives outside reducers (e.g.
   `SelectionBootstrapper`, session resolution helpers) and decide whether it
   becomes reducer state, dependency, or inline effect.
3. Define common delegate action enums for cross-feature messaging (e.g.
   `.llm(.delegate(.modelsUpdated(payload)))`).
4. Add the migration roadmap to `docs/architecture.md` and keep
   `docs/codestyle.md` reference for TCA conventions (already in place).

### Phase 1 – Root reducer scaffolding
1. Create `WorkflowRootFeature` under `Valdis/Features/Root/` (or extend the
   existing `RootFeature` if we collapse navigation + runtime). State should
   embed child states for each active workflow domain:
   - Environment/bootstrap
   - LLM capability
   - STT capability
   - TTS capability
   - Realtime server control
2. Mirror the action enum with cases for each child (`case llm(LLMFeature.Action)`
   etc.) plus top-level intents like `.start` or `.delegate`.
3. Wire `Scope` reducers for each child and add a `Reduce` block that routes
   delegate actions between siblings (e.g. LLM delegates feeding TTS selectors).
4. Introduce dependencies that were previously injected into `WorkflowRuntime`
   (storage, session factory, server runner) via `@Dependency` wrappers.
5. Keep the actor live by embedding it as a dependency for unported workflows;
   expose a shim child reducer that forwards actions to `WorkflowRuntimeClient`
   until that area is migrated. The shim’s effects must translate runtime
   completions into actions so the root still observes a pure action stream.

### Phase 2 – Port environment/bootstrap flow
1. Extract `handle(initEnvironmentIntent:)` logic into a dedicated reducer (e.g.
   `EnvironmentBootstrapFeature`).
2. Convert the bootstrapper to a dependency that performs the same async work
   inside `.run` effects that emit `.response`/`.failed` actions.
3. Update callers (e.g. `AppEnvironmentCoordinator`) to dispatch actions instead
   of calling the runtime client.
4. Remove the corresponding branch from `WorkflowRuntime`.

### Phase 3 – Port capability workflows
Repeat for each capability (LLM, STT, TTS):
1. Model state mirroring the runtime’s transient context (`isLoading`, active
   selections, progress flags).
2. Translate each intent handler into reducer actions/effects. For example,
   `handleListModels` becomes `.listModelsRequested` → effect that resolves a
   session and emits `.modelsResponse`/`.failed` actions.
3. Move shared helpers (e.g. `resolveLLMSession`) into reusable dependencies or
   static helper methods scoped to the reducer module.
4. Replace runtime-level callbacks with delegate or domain actions that mutate
   state directly. Effects should emit progress/response actions instead of
   relying on shared streams.
5. Update every feature using `WorkflowRuntimeClient.run(.llm(...))` to send the
   new TCA action instead.
6. Delete migrated handlers from the actor and assert via tests that reducers
   still serialize persistence writes.

### Phase 4 – Realtime server reducer
1. Port `handle(serverIntent:)` into a reducer that talks directly to
   `RealtimeServerWorkflowRunner` via dependencies.
2. Surface server status updates as delegate actions (e.g.
   `.delegate(.statusChanged(...))`) so parent features can react (e.g. update
   UI contexts).
3. Replace `RealtimeServerConnector` initialization paths to use the store.

### Phase 5 – Decommission actor & clients
1. Remove the remaining `WorkflowRuntime` actor once all callers dispatch TCA
   actions.
2. Delete `WorkflowRuntimeClient` and replace dependency lookups with store
   scoping or direct dependencies.
3. Simplify `ValdisApp` bootstrapping: create a single root store that embeds
   navigation (`RootFeature`) and workflow reducers.
4. Update documentation (`docs/architecture.md`, `docs/workflow.md`) to reflect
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
- [ ] Root reducer scaffolding landed with adapter reducers for yet-unported
      workflows.
- [ ] Environment bootstrap reducer migrated.
- [ ] LLM, STT, and TTS reducers migrated with delegate routing.
- [ ] Realtime server reducer migrated.
- [ ] Actor + client removed; documentation updated accordingly.
- [ ] Test suite covers new reducers and critical workflows.

Keep the plan synchronized with `docs/architecture.md` as phases complete.

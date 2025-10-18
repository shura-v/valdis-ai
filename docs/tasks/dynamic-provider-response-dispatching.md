# Runtime Workflow Coordination

## Background
- `ProviderResponseDispatching` is selected during `ValdisApp` startup, so changing `AppSettings.isUsingLocalRealtimeServer` requires recreating the app dependencies to swap between realtime and local inference.
- `ChatConversationService` holds onto the dispatcher chosen at launch and uses the `requiresConnection` flag to decide whether retries are allowed offline, preventing seamless transport changes at runtime.
- Architecture notes in [docs/architecture/inference-architecture.md](../architecture/inference-architecture.md) recommend treating the dispatcher as the transport boundary between UI and inference workflows. The same boundary is the natural place to introduce a more general workflow orchestrator that can evolve beyond a single provider dispatch implementation.

## Goals
1. Replace the static dispatcher selection in `ValdisApp` with a workflow manager that can evaluate `AppSettings.isUsingLocalRealtimeServer` on demand and route work accordingly.
2. Allow switching between realtime and local inference flows without restarting the application or recreating `ChatConversationService`.
3. Preserve a single shared instance that caches dependencies (e.g. `RealtimeAgent`, `InferenceWorkflowRunner`) while exposing the appropriate dispatcher surface to the UI layer.
4. Establish an extensible place to plug in future workflow engines (e.g. LangGraph) without rewriting UI integrations.

## Work Items
- **Introduce a workflow manager layer**
  - Implement a `WorkflowManager` (or similar) that owns both the realtime and local inference entry points and can later host additional workflows.
  - Lazily construct and cache the entry points, wiring shared dependencies like `LLMProviderRealtimeContext`, `RealtimeAgent`, and `InferenceWorkflowRunner`.
  - Expose an API (`dispatcher(for:)`, `runWorkflow(_:)`, etc.) that chooses the active entry point based on the latest `AppSettings` flag.
  - Keep the manager interface agnostic to concrete transports so that new workflow engines (such as LangGraph) can be slotted in with minimal surface changes.

- **Evaluate AppSettings per workflow start**
  - When starting or resuming a workflow, read the current value of `AppSettings.isUsingLocalRealtimeServer` and choose the appropriate transport.
  - Avoid long-lived subscriptions; the manager should fetch the latest setting as part of workflow orchestration so toggling the flag takes effect on the next run.
  - Provide hooks (e.g. completion callbacks or status updates) if consumers need to react when the active transport changes during a new workflow launch.

- **Update ChatConversationService integration**
  - Replace the stored `ProviderResponseDispatching` instance with a reference to the new manager layer.
  - Forward `provider.response.create` events through the manager, letting it choose the appropriate entry point per call.
  - Adjust retry logic to consult the manager for the current `requiresConnection` value instead of caching it at initialization.

- **Clean up ValdisApp composition**
  - Construct the manager in `ValdisApp` using existing dependencies and inject it into `ChatConversationService`.
  - Remove conditional dispatcher creation logic from the app bootstrap, delegating transport selection entirely to the manager.
  - Add targeted tests (unit or integration) to confirm switching the flag reroutes traffic without requiring a restart.

## Definition of Done
- Toggling `AppSettings.isUsingLocalRealtimeServer` at runtime immediately changes where `provider.response.create` events are dispatched, with no app restart.
- `ChatConversationService` and other consumers interact with a single workflow manager surface rather than storing individual dispatcher implementations.
- Automated tests cover both realtime and local flows and include at least one scenario validating dynamic transport switching.
- Documentation or inline comments reference the manager as the transport boundary, keeping `docs/architecture/inference-architecture.md` accurate.

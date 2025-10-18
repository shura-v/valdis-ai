# Milestone 3 — Split server and local entry points

## Background
- Milestone 2 introduced the shared `InferenceWorkflowRunner` and refactored `OllamaProvider` to delegate orchestration. The runner now coordinates message persistence, cancellation, and state transitions while providers focus on model-specific streaming.
- The current iOS setup defaults to `ProviderKind.serverBacked`, exposing a dedicated setup view (`ServerBackedProviderSetupView`) and relying on the realtime bridge for model enumeration. This ensures mobile clients favour the remote workflow created in the latest PR.
- Milestone 3 from [docs/architecture/realtime-provider-flow.md](../architecture/realtime-provider-flow.md#milestone-3-%E2%80%94-split-server-and-local-entry-points) requires decoupling server-backed and local inference entry points while reusing the workflow runner.

## Goals
1. Establish a server-backed provider entry point on iOS that sends `provider.response.create` events through `RealtimeAgent` but delegates orchestration to `InferenceWorkflowRunner` via `RealtimeRoutes`.
2. Introduce a local (macOS) entry point that constructs the workflow runner with local repositories/event emitters so inference can execute without websocket dependencies.
3. Ensure both entry points share the same runner API, preparing for a future LangGraph-Swift migration without disrupting external consumers.

## Work Items
- **Audit current provider factories**
  - Review `AppDependencies.bootstrapSelectionsIfNeeded` and `ProviderFactory.makeLLM` usage to confirm the correct provider implementation is instantiated for `.serverBacked` and `.ollama` selections.
  - Document or adjust `ProviderKind` handling so that the new local wrapper can coexist with the existing `OllamaProvider` implementation.

- **Define the server-backed entry point**
  - Locate the existing realtime bridge (e.g. `RealtimeRoutes`, `RealtimeAgent`) and confirm how `provider.response.create` payloads are produced after the workflow runner refactor.
  - Implement a `ServerBackedProvider` (or equivalent adaptor) that exposes the LLM provider interface for iOS, forwards requests to the realtime server, and surfaces streaming updates back through the runner. Reuse the runner injected in `OllamaProvider` where possible.
  - Ensure server-backed flows keep using shared persistence through `InferenceWorkflowRunner` so events emitted by `RealtimeRoutes` remain consistent with local flows.

- **Introduce the local macOS entry point**
  - Create a lightweight wrapper (e.g. `LocalInferenceProvider`) that bypasses realtime transport but wires the same repositories/event emitter (`ConversationRepo`, `MessageRepo`, `RealtimeEventEmitter`) into the runner.
  - Update macOS-specific bootstrap logic to instantiate the local wrapper by default while continuing to use `.ollama` settings for backwards compatibility.

- **Shared runner wiring**
  - Extract or extend dependency injection so both the server-backed and local entry points receive an `InferenceWorkflowRunner` configured with the appropriate repositories and inference context.
  - Add targeted unit tests covering:
    - Server-backed provider invoking the runner when realtime responses arrive.
    - Local provider executing the runner synchronously without websocket mocks.
    - Regression checks for cancellation and state transitions through the shared runner.

- **Documentation & onboarding**
  - Update setup guidance (e.g. `LLMProviderSetupView`, onboarding docs) to reflect the new split entry points while preserving the default iOS server-backed messaging.
  - Capture manual verification steps ensuring both flows satisfy the checklist from Milestone 1 (conversation loading, message persistence, cancellation, inference state changes).

## Open Questions
- How should credentials or connection metadata be shared between the realtime bridge and the new local wrapper without duplicating configuration storage?
- Do we need feature flags to toggle between server-backed and local entry points during rollout, or can selection be inferred from platform defaults plus explicit user overrides?

## Definition of Done
- Both server-backed and local inference flows route through `InferenceWorkflowRunner` with minimal conditional logic inside providers.
- Realtime websocket interactions remain confined to the server-backed entry point; the local wrapper operates entirely offline.
- Tests and documentation cover the new split while keeping Milestone 2 behaviour (server-backed default on iOS) intact.

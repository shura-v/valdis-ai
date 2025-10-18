# Realtime Provider Flow Steps

This document summarises how realtime text inference is coordinated between the websocket routes and the Ollama LLM provider. It highlights the sequence of steps for loading a conversation, writing messages, cancelling an active inference, and starting a new inference run. The key collaborators are the conversation and message repositories, the realtime event emitter, and the inference context store (which keeps track of the active inference task and exposes cancellation APIs).

## Step-by-step walkthrough

| Step | Location | Dependencies | Description |
| --- | --- | --- | --- |
| Load conversation | `RealtimeRoutes.handleProviderResponseCreate` delegates into `OllamaProvider.handleProviderResponseCreate`, which calls `conversationRepo.snapshot` | `conversationRepo` (from `LLMProviderRealtimeContext`), `SelectionContext` (for provider resolution) | The route retrieves the currently configured provider. Inside the provider we load the latest conversation snapshot before mutating state. A placeholder conversation is created if the snapshot is missing. |
| Persist provider messages | `OllamaProvider.handleProviderResponseCreate` iterates `event.messages` and calls `messageRepo.insert` for each unseen payload | `messageRepo`, `conversationRepo`, `eventEmitter` | Each non-empty payload is written to storage, and corresponding realtime events are emitted so connected clients receive the updates. Existing message IDs are tracked and produce `message.ignored` events. |
| Cancel active inference | `OllamaProvider.handleProviderResponseCreate` checks `inferenceStore.hasActiveInference` and calls `inferenceStore.cancel` before launching a new run; `RealtimeRoutes.handleConversationDelete` also cancels when removing a conversation | `inferenceStore`, `eventEmitter` | Before kicking off a new run (or deleting a conversation) the active inference task is cancelled to avoid duplicate completions and to free resources. |
| Start new inference | `OllamaProvider.handleProviderResponseCreate` allocates a new inference ID, stores it in `inferenceStore`, marks the conversation as `.streaming`, and calls `startInference` | `inferenceStore`, `conversationRepo`, `eventEmitter`, `graphRunner`, `contextStore.uuidGenerator` | A fresh inference run is launched, the conversation state is updated for subscribers, and the background task streams completion tokens. Success and failure paths update conversation state and emit message events. |

## Test checklist for refactoring

Each side effect should have explicit verification once the flow is refactored:

### Load conversation
- **Unit**: `OllamaProvider.handleProviderResponseCreate` loads an existing snapshot and creates a placeholder when missing.
- **Integration**: Starting a provider response over realtime successfully delivers conversation metadata to clients (e.g., `conversation.created` or state change broadcast).

### Persist provider messages
- **Unit**: Provider inserts new payloads via `messageRepo.insert` and skips duplicates by checking `messageRepo.getSnapshot`.
- **Integration**: A realtime provider response produces `conversation.message.created` events with the stored payloads in subscription tests.

### Cancel active inference
- **Unit**: When an inference is active, a new provider response cancels it by invoking `inferenceStore.cancel` before scheduling a replacement task.
- **Integration**: Deleting a conversation or sending a retry request clears the active inference and stops token streaming on the websocket.

### Start new inference
- **Unit**: Provider sets a new inference ID in `inferenceStore`, flips the conversation state to `.streaming`, and invokes `startInference` with the selected model.
- **Integration**: After launching a provider response, downstream streaming delivers assistant tokens and eventually transitions the conversation back to `.idle` or `.error`.

## Follow-up refactor milestones

The current document captures the baseline behaviour (Milestone 1). The remaining work can be delivered through two incremental milestones so the diff stays manageable and regressions can be detected early.

### Milestone 2 — Introduce a workflow runner

1. **Create a dedicated module** (e.g. `Valdis/Sources/Features/InferenceWorkflow/`) that defines a protocol `InferenceWorkflowRunning` and a concrete `InferenceWorkflowRunner` responsible for orchestration.
2. **Move orchestration logic** out of `OllamaProvider.handleProviderResponseCreate` into the runner: snapshot lookup, message persistence, inference cancellation, state updates, and event emission.
3. **Retain provider responsibilities**: `OllamaProvider` and future providers should only translate requests into model-specific API calls (`streamInference`, `complete`, etc.) and surface streaming events back to the runner.
4. **Add focused tests** for the runner to verify the checklist above without depending on websocket plumbing.

### Milestone 3 — Split server and local entry points

1. **Server-backed flow (iOS)**: keep `ServerBackedProvider` as the integration point with `RealtimeAgent`. It should create `provider.response.create` events and rely on `RealtimeRoutes` delegating into the workflow runner.
2. **Local flow (macOS)**: add a local provider wrapper that bypasses realtime, injecting local repositories and emitters so the runner can execute without websocket dependencies.
3. **Share the workflow runner** between both entry points, ensuring the same orchestration code paths are reused irrespective of the transport.
4. **Prepare for LangGraph** by mapping each runner step to a potential graph node, easing a future swap to LangGraph-Swift without altering external APIs.

> **Implementation note:** The app now exposes two concrete entry points. `ServerBackedInferenceEntryPoint` keeps iOS clients streaming through `RealtimeAgent`, while `LocalInferenceEntryPoint` wires the same `InferenceWorkflowRunner` directly to the local repositories on macOS so inference can run without the websocket bridge.

## UI runtime layering (TTS setup)

The assistant voice setup screen now follows a three-layer pipeline:

1. **TCA feature (`SetupTTSFeature`)** owns ephemeral UI state (busy spinner, transient errors, cached voice list) and emits domain `AppIntent` commands.
2. **`WorkflowRuntime`** interprets each `AppIntent`, executes provider- and repository-side effects (fetching Apple voices, persisting the current selection), and emits `RuntimeEvent` updates.
3. **SwiftData (`RoleSelection` models)** remains the single source of truth for the persisted selection; changes flow back into the feature via the `SelectionContext` observer.

This axis keeps UI concerns isolated while centralising side effects for reuse by future voice providers.

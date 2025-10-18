# Inference & History Coordination

This document captures the main actors that participate in inference execution and
conversation history synchronization. It complements the realtime provider flow
notes by focusing on the concrete Swift actors and services that collaborate
while a conversation is in progress.

## High-level data flow

1. **UI Layer**: `ChatConversationService` runs on the main actor and acts as the
   façade for composing messages, reacting to realtime updates, and dispatching
   inference requests on behalf of the UI.
2. **Transport Boundary**: `ProviderResponseDispatching` abstracts how
   `ChatConversationService` forwards `provider.response.create` payloads either
   to the realtime server (`ServerBackedInferenceEntryPoint`) or directly into
   the local workflow runner (`LocalInferenceEntryPoint`).
3. **Workflow Runner**: `InferenceWorkflowRunner` coordinates persistence, state
   transitions, and the call into the currently selected `InferenceWorkflowProvider`
   once a provider response arrives.
4. **Persistence Actors**: `ConversationRepo` and `MessageRepo` persist
   conversations/messages and expose history queries. They are injected through
   `LLMProviderRealtimeContext` so both realtime and local entry points share the
   same storage layer.
5. **Inference Context**: `InferenceContextStore` tracks active inference tasks so
   retries and cancellations stay consistent across transports.

The following sections describe each component in more detail and outline how
history replay is assembled.

## UI selection pipeline

Provider setup screens now follow a strict layering contract:

- **TCA features** hold ephemeral UI state (loading flags, transient errors, the
  currently listed voices) and expose typed actions for every user intent.
- **`WorkflowRuntime`** executes those intents, translating them into domain
  operations (`AppIntent → GraphIntent`) and emitting `RuntimeEvent`s with the
  results. This is the single entry point for effectful work in the selection
  flow.
- **SwiftData** remains the source of truth for persisted selections via
  `RoleSelectionRepo`, which the runtime calls once an intent succeeds.

This axis keeps transient UI state and orchestration logic separate from the
persisted model layer while preserving a single channel (`RuntimeEvent`) for
emitting updates back to TCA features.

## ChatConversationService

`ChatConversationService` is a `@MainActor` observable object that owns the
current conversation state, buffers outgoing user messages, and bridges the UI
with realtime transport or local execution. It keeps references to:

- The websocket-facing `RealtimeAgent` used to send subscription, history, and
  mutation events.
- The shared `AppDependencies` container for accessing `ConversationRepo` and
  `MessageRepo` actors.
- The shared `InferenceWorkflowManager`, which evaluates the current
  transport configuration and forwards work to the appropriate entry point on
  demand.

When a user sends text, the service ensures a conversation exists, writes the
message via `MessageRepo`, marks the conversation active, and then forwards a
`provider.response.create` payload through the dispatcher. For retries it checks
`requiresConnection` so offline local entry points can re-run without a socket
connection. History fetches are initiated by emitting `ConversationHistoryRequest`
events after consulting `MessageRepo.highestAcknowledgedSequence` to avoid
re-downloading already persisted items. 【F:Valdis/Core/Services/Assistant/ChatConversationService.swift†L13-L189】【F:Valdis/Core/Persistence/Repositories/MessageRepo.swift†L53-L114】

## ProviderResponseDispatching

`ProviderResponseDispatching` defines the transport boundary between the chat
service and the inference workflow. Two concrete implementations exist and are
owned by `InferenceWorkflowManager`:

- **ServerBackedInferenceEntryPoint** wraps a `RealtimeEventSending` object and
  forwards `ProviderResponseCreateEvent`s across the websocket bridge on the
  main actor. It marks `requiresConnection` as `true`, signalling that retries
  must wait for a connected socket. 【F:Valdis/Core/Services/Assistant/InferenceEntryPoints.swift†L9-L31】
- **LocalInferenceEntryPoint** resolves an `InferenceWorkflowProvider`, then
  calls into `InferenceWorkflowRunner.handleProviderResponseCreate` with a fresh
  connection identifier. This path keeps all work on-device and marks
  `requiresConnection` as `false` so retries can proceed offline. 【F:Valdis/Core/Services/Assistant/InferenceEntryPoints.swift†L33-L61】

These entry points allow the UI service to stay agnostic about whether inference
runs remotely or locally while still reusing the shared workflow runner. The
manager caches each entry point and resolves which dispatcher to use every time
work is submitted, so toggling `AppSettings.isUsingLocalRealtimeServer` takes
effect on the next request without recreating the chat service.

## InferenceWorkflowManager

`InferenceWorkflowManager` sits between the UI-facing services and the concrete
dispatchers. It lazily constructs the realtime and local entry points, reads
`AppSettings.isUsingLocalRealtimeServer` for each workflow start, and then
forwards the call to the chosen dispatcher. Consumers ask the manager whether
the active transport requires a network connection before attempting retries,
ensuring the latest configuration is respected without additional wiring in the
UI layer.

## InferenceWorkflowRunner

`InferenceWorkflowRunner` consumes `provider.response.create` payloads and drives
inference end-to-end:

1. Loads or synthesizes the target conversation through `ConversationRepo` and
   records activity timestamps.
2. Inserts any new user messages via `MessageRepo`, broadcasting creations and
   ignored duplicates through the realtime event emitter embedded in
   `LLMProviderRealtimeContext`.
3. Cancels existing inference tasks using `InferenceContextStore`, then creates a
   new inference identifier and launches the provider’s `runInference` call.
4. On success, persists the assistant response and transitions the conversation
   back to `.idle`; on failure, sets an `.error` state via `ConversationRepo` and
   emits the appropriate notifications. 【F:Valdis/Features/InferenceWorkflow/InferenceWorkflowRunner.swift†L11-L219】

Because the runner only depends on the context object, both realtime and local
entry points can share the same orchestration logic.

## InferenceWorkflowProvider & GraphRunner

Concrete providers (e.g. `OllamaProvider`) conform to
`InferenceWorkflowProvider`. The runner invokes `runInference`, which usually
calls into `GraphRunner`. `GraphRunner` prepares the latest message history by
asking `MessageRepo.latestMessages`, builds the prompt, and streams tokens from
the active `LLMProvider`. It surfaces domain-specific errors (missing provider,
empty responses, cancellations) that the runner converts into state changes.
【F:Valdis/Core/Services/Assistant/GraphRunner.swift†L12-L87】

## Persistence actors

### ConversationRepo

`ConversationRepo` is a SwiftData-backed `actor` responsible for creating,
renaming, deleting, and updating conversation records. It exposes
`markActivity`, `updateState`, and `resetStreamingStates`, which the workflow
runner and realtime routes call to keep local state synchronized. 【F:Valdis/Core/Persistence/Repositories/ConversationRepo.swift†L13-L129】

### MessageRepo

`MessageRepo` handles ordered message storage. It can insert/upsert snapshots,
assign missing sequence numbers, and answer history queries such as
`messages(since:conversationId:)` for history replay. Both the chat service and
realtime routes depend on these capabilities to keep the UI in sync with
server-pushed content. 【F:Valdis/Core/Persistence/Repositories/MessageRepo.swift†L11-L129】

### InferenceContextStore

`InferenceContextStore` is a lightweight `actor` that tracks which inference task
is running per conversation. It provides cancellation semantics and ensures
retries only proceed when the stored inference identifier matches the one the
runner launched. The store is shared between realtime routes and local entry
points through `LLMProviderRealtimeContext`. 【F:Valdis/Core/Infrastructure/Networking/Realtime/InferenceContextStore.swift†L1-L42】

## History handling

History synchronization combines client-side buffering with server-side queries:

1. `ChatConversationService` tracks the highest acknowledged sequence (excluding
   pending buffered messages) via `MessageRepo.highestAcknowledgedSequence`.
2. When history is requested, the service emits
   `ConversationHistoryRequestEvent`s through `RealtimeAgent`. 【F:Valdis/Core/Services/Assistant/ChatConversationService.swift†L128-L189】
3. On the server, `RealtimeRoutes.handleHistoryRequest` queries
   `MessageRepo.messages(since:conversationId:)`, packages the results into a
   `ConversationHistoryResponseEvent`, and sends them over the websocket.
   【F:Valdis/Core/Infrastructure/Networking/Realtime/RealtimeRoutes.swift†L244-L272】
4. As history pages arrive, the chat service clears its pending request and, if
   instructed, flushes buffered messages so the new history interleaves with
   locally queued user messages.

This flow guarantees that both realtime and local entry points rely on the same
persistence actors for truth, while `ProviderResponseDispatching` decides where
new inference work is executed.

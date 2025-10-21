# Chat Services → TCA Migration Plan

## Summary (Problem → Target State)
- **Current state:** `ChatListService` and `ChatConversationService` are long-lived `ObservableObject` singletons that coordinate realtime transport, persistence, and feature workflows via imperative state mutations. SwiftUI views (`Valdis/Features/Chat/List/ChatListView.swift`, `Valdis/Features/Chat/ChatInterfaceView.swift`) depend on these services through `@EnvironmentObject`, complicating isolation and automated testing. 【F:Valdis/Features/Chat/List/ChatListView.swift†L1-L132】【F:Valdis/Core/Services/Assistant/ChatListService.swift†L10-L112】
- **Goal:** Replace the services with domain-scoped TCA features that expose explicit state, actions, and effects. Reducers will consume typed dependency clients (Realtime, Storage, Selection, Workflow) to preserve behaviour while unlocking deterministic `TestStore` coverage and feature modularity, consistent with `docs/architecture.md` and `docs/codestyle.md` guidance on pure-TCA orchestration.

## Responsibility Maps
### ChatListService Responsibilities
- Manage the realtime connection handshake for fetching the conversation directory (`ConversationListRequestEvent`, `ConversationListResponseEvent`). 【F:Valdis/Core/Services/Assistant/ChatListService.swift†L23-L85】
- Track request lifecycle (`pendingConversationListRequestId`, timeout task) and expose loading/error state to the UI. 【F:Valdis/Core/Services/Assistant/ChatListService.swift†L14-L72】
- Issue mutation intents (rename/delete) via `RealtimeAgentProtocol`. 【F:Valdis/Core/Services/Assistant/ChatListService.swift†L33-L49】
- Reset state on disconnects and react to conversation events surfaced by `ChatConversationService`. 【F:Valdis/Core/Services/Assistant/ChatListService.swift†L51-L109】
- **Current dependencies:**
  - `agent: any RealtimeAgentProtocol` (transport client).
  - Implicit reliance on SwiftData through downstream services (list refresh triggers persistence elsewhere).

### ChatConversationService Responsibilities
- Maintain active conversation selection (synced with `AppSettings`) and orchestrate conversation history/stream subscriptions. 【F:Valdis/Core/Services/Assistant/ChatConversationService.swift†L20-L135】
- Buffer outgoing user messages until realtime acknowledgement, including conversation bootstrap flows. 【F:Valdis/Core/Services/Assistant/ChatConversationService.swift†L92-L204】
- Persist conversations/messages, manage deletion flags, update activity timestamps via `Storage` repositories (`ConversationRepo`, `MessageRepo`). 【F:Valdis/Core/Services/Assistant/ChatConversationService.swift†L207-L349】
- Coordinate with `InferenceWorkflowManaging` to submit provider events and respect connectivity requirements. 【F:Valdis/Core/Services/Assistant/ChatConversationService.swift†L215-L266】
- Handle realtime events (created/updated/deleted conversations, history responses, message lifecycle, errors) and propagate resets into `ChatListService`. 【F:Valdis/Core/Services/Assistant/ChatConversationService.swift†L270-L373】
- **Current dependencies:**
  - `agent: any RealtimeAgentProtocol` (transport)
  - `storage: Storage` (SwiftData repositories)
  - `settings: AppSettings` (persisted active conversation)
  - `chatListService: ChatListService` (cross-service coupling)
  - `selection: SelectionContext` (LLM selection for inference payloads)
  - `workflowManager: InferenceWorkflowManaging` (provider request coordinator)
  - `Logger` for diagnostics.

## Dependencies to Promote into TCA Clients
- **Realtime agent** – wrap `RealtimeAgentProtocol` interactions (connectivity state, send events, subscription streams) in a cancellable TCA client.
- **Conversation directory** – expose list/history/event streams through typed clients instead of reaching into services (`ConversationDirectoryClient`).
- **Storage repositories** – surface `ConversationRepo`, `MessageRepo` operations via dependency clients that ensure single-writer semantics (`ConversationsClient`, `MessagesClient`).
- **App settings** – replace direct mutation with a `SettingsClient` that handles active conversation persistence.
- **Selection context** – provide a `SelectionClient` for retrieving the active LLM snapshot.
- **Inference workflow** – adapt `InferenceWorkflowManaging` into a `WorkflowClient` to submit provider responses and query connectivity requirements.
- **Clock/Timer** – inject `ContinuousClock`-backed clients for timeout scheduling (replaces manual `Task.sleep`).

## Planned Reducers / Feature Modules
### ChatListFeature (new)
- **State:**
  - `@ObservableState struct State { var status: LoadingState = .idle; var conversations: IdentifiedArrayOf<ConversationSummary>; var pendingRequestId: UUID?; var shouldRetryOnConnect: Bool; }`
  - Derived bindings for renaming/deleting presentation.
- **Actions:**
  - `.onAppear`, `.agent(.didOpen/.didClose)`, `.load`, `.reload`, `.listResponse(Result<[ConversationDTO], ConversationError>)`, `.renameConfirmed`, `.deleteConfirmed`, `.timeoutFired(UUID)`, `.conversationEvent(ConversationEvent)`.
- **Effects:**
  - Request list via `RealtimeClient.requestConversationList`. Timeout managed through `Clock` effect. Rename/delete via `RealtimeClient` fire-and-forget.
- **Cancel IDs:**
  - `CancelID.listRequest` for in-flight load (cancellable on reload/disconnect).
  - `CancelID.timeout(UUID)` for per-request timeout tasks.

### ChatConversationFeature (new)
- **State:**
  - `struct State { var mode: Mode = .idle; var activeConversationId: UUID?; var bufferedMessages: IdentifiedArrayOf<BufferedMessage>; var pendingHistory: PendingHistory?; var awaitingCreation: Set<UUID>; var connection: ConnectionState; var settings: SettingsState }`
  - Embed `ChatListFeature.State` via `Scope` for shared sidebar coordination or coordinate via parent feature.
- **Actions:**
  - `.setActiveConversation(UUID?)`, `.sendText(String)`, `.historyResponse(Result<HistoryPayload, ConversationError>)`, `.realtimeEvent(ConversationEvent)`, `.workflow(.requiresConnectionResponse(Bool))`, `.flushBufferedMessages`, `.retryInference`, `.agent(.didOpen/.didClose)`, `.selectionUpdated(LLMSelection?)`.
- **Effects:**
  - History fetch via `RealtimeClient.requestConversationHistory`.
  - Outgoing message persistence via `MessagesClient.upsert`.
  - Conversation persistence updates via `ConversationsClient`.
  - Workflow submission through `WorkflowClient.submit`.
  - Settings sync via `SettingsClient.setActiveConversation`.
  - Selection lookups via `SelectionClient.currentLLM`.
- **Cancel IDs:**
  - `CancelID.history(conversationId)` for history fetch tasks.
  - `CancelID.subscription(conversationId)` for realtime conversation streams.
  - `CancelID.flush(conversationId)` for buffered message flush tasks (cancelled on disconnect).

### Composition / Parent Feature
- Introduce a `ChatRootFeature` that owns both `ChatListFeature` and `ChatConversationFeature`, coordinates environment dependencies, and mirrors the existing SwiftUI composition (`Valdis/Features/Chat/ChatInterfaceView.swift`).
- Use `@Reducer` annotations, align with `docs/codestyle.md` TCA conventions (scoped stores, `@ObservableState`, `@CasePathable`).

## Migration Strategy

### Phased execution

| Phase | Objective | Key workstreams | Primary modules |
| --- | --- | --- | --- |
| **Phase 0 – Planning & parity audit** | Validate scope, dependencies, and regression surface before coding. | Finalize this plan, confirm realtime event coverage, inventory existing tests to port. | `docs/chat-refactor-plan.md`, references in `docs/architecture.md`, `docs/codestyle.md` (no code changes yet). |
| **Phase 1 – Dependency client foundation** | Carve TCA-friendly clients that express the imperative service APIs. | Introduce live/test clients for Realtime, Conversations, Messages, Settings, Selection, Workflow, Clock; register them in `DependencyValues`; ship shim initializers that legacy services can adopt. | `Valdis/Core/Dependencies/*`, `Valdis/Core/Services/Assistant/*` (adapters), `Valdis/Core/AppDependencies.swift`. |
| **Phase 2 – Feature scaffolding behind flag** | Stand up empty reducers and wiring with a kill-switch. | Create `ChatRootFeature`, `ChatListFeature`, `ChatConversationFeature` reducers returning `.none`; expose the runtime feature flag in `ValdisApp`; keep SwiftUI views pointed at services. | `Valdis/Features/Chat/*`, `ValdisApp.swift`, `Valdis/Features/Shared/FeatureFlags.swift` (or equivalent). |
| **Phase 3 – Feature logic migration** | Port behaviour domain-by-domain while still hidden. | Move chat list flows into `ChatListFeature`; migrate conversation handling into `ChatConversationFeature`; integrate dependency clients; add `TestStore` specs and in-memory integration harness. | `Valdis/Features/ChatList/*`, `Valdis/Features/ChatConversation/*`, `ValdisTests/Chat/*`. |
| **Phase 4 – UI integration & shadow testing** | Allow runtime opt-in and exercise new reducers via UI. | Gate SwiftUI views (`ChatInterfaceView`, `ChatListView`) behind the feature flag, enable dual path rendering, run shadow sessions to compare telemetry with services. | `Valdis/Features/Chat/ChatInterfaceView.swift`, `Valdis/Features/Chat/List/ChatListView.swift`, `ValdisApp.swift`. |
| **Phase 5 – Service retirement** | Remove legacy services once the feature path is default. | Flip feature flag default to `true`, delete `ChatListService`/`ChatConversationService`, drop bridge wiring, clean up deprecated dependencies/tests. | `Valdis/Core/Services/Assistant/*`, `Valdis/Features/Realtime/*` bridges, `ValdisApp.swift`, docs cleanup. |

### Detailed steps
1. **Introduce dependency clients (Phase 1):**
   - Define live + test implementations for Realtime, Conversations, Messages, Selection, Settings, Workflow inside `Valdis/Core/Dependencies`. Wire them into the global dependency tree and ensure existing services can be composed from them for parity.
   - Add lightweight adapters so `ChatListService` / `ChatConversationService` can consume the clients during the transition, keeping behaviour identical and reducing diff overlap later.
2. **Backfill feature scaffolding (Phase 2):**
   - Add `ChatRootFeature`, `ChatListFeature`, `ChatConversationFeature` with reducers returning `.none`. Inject clients but keep SwiftUI views driven by legacy services. Toggle via a runtime flag in `ValdisApp` to select between old services and new store, defaulting to off.
   - Create shared domain models (DTOs, list item structs) to avoid coupling features directly to service types when logic lands in Phase 3.
3. **Implement feature logic incrementally (Phase 3):**
   - Port chat list flows (load/reload/rename/delete) into `ChatListFeature` using new clients while the feature flag keeps UI off. Cover cancellation paths with `TestStore` specs aligned to `docs/architecture.md` guidelines.
   - Port conversation logic (selection, history, buffering, workflow submission, event handling) into `ChatConversationFeature`. Validate behaviour with integration harness while feature flag remains off, adding focused regression tests.
4. **Integrate with SwiftUI views (Phase 4):**
   - Update `ChatInterfaceView` and `ChatListView` to consume `StoreOf<ChatRootFeature>` / `StoreOf<ChatListFeature>` when the flag is on. Maintain legacy path for rollback and capture user telemetry to compare parity.
   - Shadow the new reducers in internal builds to confirm realtime, persistence, and workflow interactions under production load before fully enabling.
5. **Remove services and flag (Phase 5):**
   - Once parity is confirmed, flip the flag on by default, remove `ChatListService` / `ChatConversationService` and their environment-object usage, delete bridge code.
   - Clean up dependency shims, migrate documentation references, and freeze new tests as the canonical coverage.

### Module Impact (per step)
- **Phase 1:** `Valdis/Core/Dependencies/*` (new clients), adapters in `Valdis/Core/Services/Assistant/*`, dependency registration docs.
- **Phase 2:** `Valdis/Features/ChatList`, `Valdis/Features/ChatConversation` (new reducers), `Valdis/Features/Chat/ChatInterfaceView.swift` (feature flag wiring).
- **Phase 3:** `Valdis/Features/ChatList/*`, `Valdis/Features/ChatConversation/*`, `ValdisTests/Chat/*` (new tests and harness).
- **Phase 4:** `Valdis/Features/Chat/ChatInterfaceView.swift`, `Valdis/Features/Chat/List/ChatListView.swift`, telemetry toggles in `ValdisApp.swift`.
- **Phase 5:** `Valdis/Features/Realtime/RealtimeAgentEventBridge.swift`, `Valdis/Core/Services/Assistant/*` (removal), `Valdis/ValdisApp.swift` (flag cleanup).

## Testing Plan (Step 2 Requirement)
- **Unit / TCA Tests:**
  - Create `ChatListFeatureTests` using `TestStore` to verify load/reload flows, timeout cancellation, rename/delete action wiring, and realtime event reactions (list refresh, error handling).
  - Create `ChatConversationFeatureTests` to cover conversation selection, buffered message flush, history request lifecycle, realtime event handling (created/updated/deleted, message acknowledgements), and workflow retry behaviour.
- **Integration Tests:**
  - Add an integration test harness (in `ValdisTests`) that spins up stores with live-ish dependencies (e.g., in-memory storage, stub realtime agent) to assert end-to-end flows: new conversation creation, message send/ack, and list refresh interplay.
  - Port any existing UI snapshot tests to interact with store-driven state instead of services (if applicable).
- **Regression Guards:**
  - Ensure cancel IDs produce `.cancel(id:)` effects under duplicate `.load`/`.subscribe` triggers, aligning with guidance from `docs/architecture.md`.

---
- Step 3 (execution) follows once this plan is approved: implement clients/interfaces, build reducers, then retire services.

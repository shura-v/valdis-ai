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
1. **Introduce dependency clients:**
   - Define live + test implementations for Realtime, Conversations, Messages, Selection, Settings, Workflow inside `Valdis/Core/Dependencies`. Wire them into the global dependency tree and ensure existing services can be composed from them for parity.
2. **Backfill feature scaffolding (behind feature flag):**
   - Add `ChatRootFeature`, `ChatListFeature`, `ChatConversationFeature` with reducers returning `.none`. Inject clients but keep SwiftUI views driven by legacy services. Toggle via a runtime flag in `ValdisApp` to select between old services and new store, defaulting to off.
3. **Implement feature logic incrementally:**
   - Port chat list flows (load/reload/rename/delete) into `ChatListFeature` using new clients while the feature flag keeps UI off.
   - Port conversation logic (selection, history, buffering, workflow submission, event handling) into `ChatConversationFeature`. Validate behaviour with integration harness while feature flag remains off.
4. **Integrate with SwiftUI views:**
   - Update `ChatInterfaceView` and `ChatListView` to consume `StoreOf<ChatRootFeature>` / `StoreOf<ChatListFeature>` when the flag is on. Maintain legacy path for rollback.
5. **Remove services and flag:**
   - Once parity is confirmed, flip the flag on by default, remove `ChatListService` / `ChatConversationService` and their environment-object usage, delete bridge code.

### Module Impact (per step)
- **Step 1:** `Valdis/Core/Dependencies/*` (new clients), `docs` updates, no feature modules yet.
- **Step 2:** `Valdis/Features/ChatList`, `Valdis/Features/ChatConversation` (new reducers), `Valdis/Features/Chat/ChatInterfaceView.swift` (feature flag wiring).
- **Step 3:** `Valdis/Features/Realtime/RealtimeAgentEventBridge.swift`, `Valdis/Core/Services/Assistant/*` (removal), `Valdis/ValdisApp.swift` (flag cleanup).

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

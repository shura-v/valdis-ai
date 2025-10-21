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
- Resolve the active chat provider through `ChatSelectionClient`, then use a transport-aware façade on `ChatWorkflowClient` (or a dedicated `ChatProviderSessionsClient` if Phase 1 surfaces it) to vend the correct session API for realtime, REST, or offline transports before scoping the result to child features. The façade keeps the capability-session lifecycle identical to the `WorkflowSessionsClient` contract described in `docs/architecture.md`, so reducers participate in the same cancellation and teardown rules when providers change or become unavailable.【F:docs/architecture.md†L1-L121】
- Wire `ChatRootFeature` to publish the resolved façade as reducer dependencies (e.g. `chatProviderSessions` or `workflowRealtimeSession`) so Phase 3 reducers can call a single dependency surface when they need to enqueue realtime events, poll REST endpoints, or trigger offline fallbacks. Naming the dependency up-front gives reducers a stable API regardless of how the underlying provider is obtained.
- Share the resolved façade across chat surfaces that need the same transport session. When a provider exposes distinct handles for directory and transcript operations (e.g. realtime stream for list events and message acknowledgements), `ChatRootFeature` should cache them in a single dependency payload so both `ChatListFeature` and `ChatConversationFeature` reuse the existing handshake instead of reconnecting independently. The façade must carry enough context (such as session IDs or subscription tokens) for reducers to join their respective streams without duplicating work while still honouring cancellation requirements from `docs/architecture.md`.
- Use `@Reducer` annotations, align with `docs/codestyle.md` TCA conventions (scoped stores, `@ObservableState`, `@CasePathable`).

> **Phase alignment check.** These composition requirements remain part of the Phase 2 scaffolding even after landing the Phase 1 dependency clients because they only describe how the reducer tree resolves already-defined dependencies. Finishing Phase 1 simply makes the façade available—no additional transport logic is required until Phase 3 brings reducers online.

## Migration Strategy

## Phase 0 audit outcomes

### Realtime and workflow event coverage
- **Directory lifecycle** – `ChatListService` issues list, rename, and delete requests and tracks the in-flight identifier plus a manual timeout when the realtime agent is connected.【F:Valdis/Core/Services/Assistant/ChatListService.swift†L12-L145】
- **Conversation orchestration** – `ChatConversationService` reacts to every `Conversation*` realtime event (created, updated, history response, message created/updated/ignored, deleted) and funnels list responses and errors back through the list service to keep both services synchronised.【F:Valdis/Core/Services/Assistant/ChatConversationService.swift†L307-L446】
- **Workflow submission path** – Outgoing messages are buffered until `flushBufferedMessages` can call `InferenceWorkflowManaging.submit`, preserving model/params from the active selection context while respecting the realtime connection gate.【F:Valdis/Core/Services/Assistant/ChatConversationService.swift†L152-L199】【F:Valdis/Core/Services/Assistant/ChatConversationService.swift†L212-L383】

### Persistence & side-effect inventory
- `ChatConversationService` is the single writer for conversations/messages today: it creates placeholder conversations, upserts user messages, imports server DTOs, clears deletion flags, marks activity, and updates per-conversation state through `Storage` repositories.【F:Valdis/Core/Services/Assistant/ChatConversationService.swift†L96-L520】
- List retries rely on the service-level timeout task; migrating to TCA will require a clock-driven effect with cancel IDs consistent with our long-running effect policy in `docs/architecture.md` and `docs/codestyle.md`.【F:Valdis/Core/Services/Assistant/ChatListService.swift†L107-L145】【F:docs/architecture.md†L54-L121】【F:docs/codestyle.md†L61-L83】

### UI integration surface
- SwiftUI renders continue to source state from `ChatListService`/`ChatConversationService` via `@EnvironmentObject` in `ChatInterfaceView` and `ChatListView`; both views refresh realtime data on connection changes and send rename/delete actions directly to the services.【F:Valdis/Features/Chat/ChatInterfaceView.swift†L9-L134】【F:Valdis/Features/Chat/List/ChatListView.swift†L4-L177】
- Sidebar selection changes immediately call into `ChatConversationService.setConversationId`, so the TCA composition must continue to drive selection in sync with SwiftData queries to avoid flicker when the active conversation disappears.【F:Valdis/Features/Chat/List/ChatListView.swift†L76-L120】【F:Valdis/Core/Services/Assistant/ChatConversationService.swift†L70-L150】

### Test & tooling baseline
- Existing `ValdisTests` targets workflow/setup reducers (for example `LLMSelectionFeatureTests` and `WorkflowRealtimeServerFeatureTests`) and does not exercise chat services, so Phase 3 must introduce fresh `TestStore` suites and an integration harness.【F:ValdisTests/LLMSelectionFeatureTests.swift†L1-L40】【F:ValdisTests/WorkflowRealtimeServerFeatureTests.swift†L1-L40】
- Observe that realtime behaviour today is validated only through manual QA; capturing parity requires deterministic dependency clients that can replay the events enumerated above.

### Regression hotspots to guard during migration
- Conversation bootstrap relies on `awaitingConversationCreation` bookkeeping to keep buffered messages until the server echoes a `conversationCreated` event; a reducer-based version must preserve the same queue semantics before deleting placeholders or clearing buffers.【F:Valdis/Core/Services/Assistant/ChatConversationService.swift†L96-L170】【F:Valdis/Core/Services/Assistant/ChatConversationService.swift†L337-L405】
- History replay gating (`pendingHistoryRequest`, `shouldFlushBufferAfterHistory`) prevents duplicate fetches and ensures buffered messages flush after a backfill, so cancel IDs and effect routing need explicit tests once ported.【F:Valdis/Core/Services/Assistant/ChatConversationService.swift†L172-L385】
- Timeout-driven error presentation on the list should remain user-facing, including the retry button path currently wired through `reloadConversationList()` in the SwiftUI view.【F:Valdis/Core/Services/Assistant/ChatListService.swift†L33-L145】【F:Valdis/Features/Chat/List/ChatListView.swift†L36-L176】

These findings complete Phase 0: the migration surface is mapped, dependencies to promote into clients are confirmed, and the absence of automated coverage has been recorded so Phase 3 can prioritise new TCA tests.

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
   - Add lightweight adapters so `ChatListService` / `ChatConversationService` can consume the clients during the transition, keeping behaviour identical and reducing diff overlap later. Introduce the transport façade API (e.g. `ChatWorkflowClient.session(for:)` or a new `ChatProviderSessionsClient`) that `ChatRootFeature` will depend on when resolving provider-specific sessions.
2. **Backfill feature scaffolding (Phase 2):**
   - Add `ChatRootFeature`, `ChatListFeature`, `ChatConversationFeature` with reducers returning `.none`. Inject clients but keep SwiftUI views driven by legacy services. Toggle via a runtime flag in `ValdisApp` to select between old services and new store, defaulting to off.
   - Create shared domain models (DTOs, list item structs) to avoid coupling features directly to service types when logic lands in Phase 3.
3. **Implement feature logic incrementally (Phase 3):**
   - Port chat list flows (load/reload/rename/delete) into `ChatListFeature` using new clients while the feature flag keeps UI off. Cover cancellation paths with `TestStore` specs aligned to `docs/architecture.md` guidelines.
 - Port conversation logic (selection, history, buffering, workflow submission, event handling) into `ChatConversationFeature`. Reducers should resolve the active transport façade via the dependency introduced above (e.g. `chatProviderSessions`) so realtime, REST, and offline providers follow the same start/stop lifecycle and cancel IDs outlined in `docs/architecture.md`. Validate behaviour with integration harness while feature flag remains off, adding focused regression tests.
 - Ensure both chat reducers reuse the façade’s cached sessions so list refreshes and message streams share subscriptions when supported by the provider. Where transports require independent channels, expose that detail from the façade explicitly (e.g. `providerSessions.makeDirectoryStream()` vs `providerSessions.conversationStream(conversationId:)`) so reducers can join without re-negotiating selection or capability leases.

#### Phase 3 breakdown (incremental landing strategy)

To keep the migration reviewable and aligned with the cancellation/testing policies in `docs/architecture.md` and the reducer conventions in `docs/codestyle.md`, split Phase 3 into the following review-sized slices:

- **Phase 3a – Chat list effects + state parity**
  - Lift `ChatListService` behaviour into `ChatListFeature`, starting with `.onAppear`/`.load` → `.listResponse` wiring and the timeout watchdog. Mirror the existing `pendingConversationListRequestId` semantics by storing the ID in state and scheduling a `Clock`-driven effect cancellable with `CancelID.listRequest` and `CancelID.timeout(id)`.
  - Port rename/delete intents into reducer actions so tests can assert fire-and-forget send semantics through `ChatWorkflowClient` (or the façade returned from `providerSessions`).
  - Author `ChatListFeatureTests` that: (a) prove duplicate `.load` cancels the previous effect, (b) validate timeout cancellation on `.agent(.didClose)`/`.reload`, and (c) exercise realtime event reducers with deterministic stubs.

- **Phase 3b – Conversation lifecycle & workflow submission**
  - Move selection and history orchestration into `ChatConversationFeature`, introducing structured state for `pendingHistory`, `bufferedMessages`, and `awaitingCreation` that mirrors the service flags. Each async path must adopt explicit cancel IDs (`.history(conversationId)`, `.subscription(conversationId)`, `.flush(conversationId)`) to satisfy the lifecycle guarantees documented in `docs/architecture.md`.
  - Replace direct storage mutations with `ConversationsClient` / `MessagesClient` calls, ensuring reducers keep persistence and workflow interactions testable. Route workflow submission exclusively through `ChatWorkflowClient.providerSessions()` so capability requirements continue to flow through the façade.
  - Back the migration with `ChatConversationFeatureTests` that step through: conversation creation + acknowledgement, history replay gating, buffered message flush on success/failure, transport disconnect handling, and workflow retry paths.

- **Phase 3c – Shared façade reuse & integration harness**
  - Compose both reducers under `ChatRootFeature`, injecting shared façade dependencies resolved during Phase 2 so directory + transcript subscriptions reuse the same transport session (or intentionally request separate ones when required by the provider contract).
  - Add a targeted integration harness in `ValdisTests/Chat/` that spins stores with in-memory dependency clients (clock, storage, realtime façade) and replays cross-feature scenarios: new conversation bootstrap, concurrent list refresh, workflow connectivity requirement updates.
  - Capture regressions by asserting cancellation on provider change (selection update) and verifying the reducers cleanly tear down subscriptions via `.cancel(id:)` on feature disposal, matching the teardown policy in `docs/architecture.md`.

### After Phase 1: immediate next steps
- [x] **Confirm façade availability.** `ChatWorkflowClient` now exposes a `providerSessions` façade that resolves `ChatWorkflowProviderSession` handles for any `InferenceWorkflowTransport`, giving upcoming reducers a single entry point for realtime, REST, or offline dispatching without bypassing the dependency client.【F:Valdis/Core/Dependencies/ChatWorkflowClient.swift†L1-L80】【F:Valdis/Core/Services/Assistant/WorkflowManager.swift†L4-L86】
- [x] **Start Phase 2 scaffolding.** Empty `ChatRootFeature`, `ChatListFeature`, and `ChatConversationFeature` reducers plus a runtime feature flag landed behind the existing service-driven UI so we can toggle the store-backed path later without affecting production flows.【F:Valdis/Features/ChatRoot/ChatRootFeature.swift†L1-L33】【F:Valdis/Features/ChatList/ChatListFeature.swift†L1-L15】【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L1-L15】【F:Valdis/Features/Shared/FeatureFlags.swift†L1-L11】【F:Valdis/ValdisApp.swift†L41-L184】【F:Valdis/Features/Chat/ChatInterfaceView.swift†L1-L88】
- [x] **Schedule Phase 3 migration tasks.** Follow-up work for list loading, conversation orchestration, and cancellation/test coverage is tracked in `docs/todo.md` with explicit references to the cancellation policy in `docs/architecture.md` so subsequent PRs can focus on behaviour parity.【F:docs/todo.md†L13-L23】
4. [x] **Integrate with SwiftUI views (Phase 4):**
   - `ChatInterfaceView` and `ChatListView` now render through scoped `StoreOf<ChatRootFeature>` instances whenever `FeatureFlags.isChatTCAEnabled` is true, while preserving the service-backed path for opt-out builds.【F:Valdis/Features/Chat/ChatInterfaceView.swift†L12-L186】【F:Valdis/Features/Chat/List/ChatListView.swift†L1-L249】
   - `ValdisApp` provisions a shared `ChatRootFeature` store and injects it via the environment so shadow sessions can exercise realtime flows without disturbing the existing services.【F:Valdis/ValdisApp.swift†L55-L137】
   - Continue shadowing the reducers in internal builds to compare telemetry against the legacy services before enabling by default.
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

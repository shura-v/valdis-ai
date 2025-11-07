## 2025-11-07 10:40 – Disconnect cancellation rollback
- Removed the before-disconnect handlers in `RealtimeRoutes`, `LocalMessageFacet`, `ServerBackedMessageFacet`, and `ChatClient` so provider switches or flaky networks no longer kill in-flight inference; requests now finish naturally and their results arrive via history sync.
- Simplified `ChatClient` to cancel only by conversation, dropped the connection-scoped APIs/tests, and updated the docs to reflect the new “fire-and-forget” model.
- Deleted the unused `cancelActiveForConnection` surface from local/server facets plus the connection-level cancellation tests; future stop actions will go through explicit reducer events instead of connection hooks.
- Server-backed selections with an empty endpoint (fresh iOS installs) now keep the LLM session idle instead of repeatedly trying to connect, so the setup screen waits quietly until a valid base URL is applied.

## 2025-11-07 10:08 – Local inference cancellation
- Taught `InferenceRunner`/`InferenceContextStore` to track cancellable metadata and added a `LocalMessageFacet` hook so we can terminate active local runs without waiting for the session to tear down.
- `LocalMessageFacet` now tracks websocket connections and fulfills `cancelActiveForConnection`, so realtime disconnects and provider switches kill the right local run without blocking the next one.
- `ChatConversationFeature` now cancels both local and server-backed inference before flushing buffered messages, so users can send a new prompt immediately even if the previous one is mid-stream.

## 2025-11-07 09:47 – Model switch lease deadlock fix
- Reordered the LLM selection reset sequence so chat/session keep-alive cancel their active inference tasks before `CapabilitySessionsClient.reset(.llm)` waits on leases, preventing the endless “Loading conversation…” and “Local inference session is currently unavailable.” loops after switching providers.

## 2025-11-07 09:34 – Setup observer injection fix
- Created dedicated `CapabilitySetupViewFeature` stores in `ValdisApp`, wired them with `SetupSessionsClient`, and exposed them through `CapabilitySetupStores` so SwiftUI never spins up uninitialized observers.
- Updated `CapabilitySetupView`, `SetupTabsView`, and `InitialSetupView` to consume the injected observers, which fixes the `SetupSessionsClient.observe(llm)` unimplemented crashes.

## 2025-11-07 09:20 – Selection refactor plan
- Captured the environment-to-TCA migration steps in `docs/tasks/selection-refactor.md`, detailing the reducer changes, UI cleanup, and wiring removal needed to eliminate `setup*` environment keys.

## 2025-11-07 09:05 – Stage Z checklist audit
- Audited Stage Z (legacy session removal) and marked the remaining bullet points as complete: UI/setup/realtime now use `CapabilitySessionsClient` exclusively, `SelectionContext` is gone from DI, readiness flows through `SessionState`, and `CapabilitySessionRegistry` exposes only the final surface.
- Verified and checked off the outstanding Target State goals (registry events/before-disconnect hooks and “single session pipeline”) with inline references in `docs/tasks/done/migration.md`.
- Linked the relevant source references inside `docs/tasks/done/migration.md` so future reviewers can see where the guarantees live.

## 2025-11-07 08:43 – Stage G test & docs hardening
- Added `ValdisTests/v2/History/HistoryPipelineTests` covering history sync events, before-disconnect hooks, and the local/server mode gate so regressions surface before Stage Z cleanup.
- Documented the finalized history pipeline responsibilities in `docs/architecture/sessions.md` and marked the Stage G checklist items as complete in `docs/tasks/done/migration.md`.

## 2025-11-07 08:05 – Selection gate multi-window fixes
- Selection gate now tracks how many windows/scenes are visible so multi-window setups (macOS/iPadOS) keep `SelectionClient` observing even if one scene closes.
- Bootstrap failures no longer block the UI: we log the error, mark the gate as ready, and let users continue while observation retries in the background.

## 2025-11-07 07:33 – Stage F cleanup checklist
- Audited chat, history, keep-alive, realtime, and inference surfaces to ensure they run purely through `CapabilitySessionsClient`/`InferenceSessionsClient`, with no remaining `ProviderDescriptor`/`SelectionContext` adapters in the code paths.
- Updated `docs/tasks/done/migration.md` Stage F to reflect the completed cleanup and cross-linked the selection task notes for future telemetry/throttling follow-ups.

## 2025-11-07 07:26 – Stage F: Selection pipeline actorized
- Replaced the SwiftUI-driven `SelectionContextProvider`/`SelectionWindowLifecycle` stack with `SelectionFeature` + `SelectionClient`, so capability session updates run inside an actor, enforce reset ordering, and gate the root scene via TCA rather than environment objects.
- Deleted `SelectionContext`, its provider/lifecycle helpers, and the legacy tests; added `ValdisTests/SelectionClientTests.swift` plus `RoleSelectionSnapshot` under the domain models to keep setup reducers compiling.
- Updated `ValdisApp`, `docs/architecture.md`, `docs/architecture/setup.md`, and `docs/tasks/selection.md` to document the new flow, and recorded the progress under Stage F in `docs/tasks/done/migration.md`.

## 2025-11-07 12:45 – Removed legacy capability session dependency
- Dropped the unused `legacyCapabilitySessions` dependency alias, removed its injection from `ValdisApp`, and deleted the dedicated dependency key so features now rely solely on `CapabilitySessionsClient`.
- This cleans up another Stage F prerequisite while keeping the legacy registry instantiated only inside the app container for factories/tests.

## 2025-11-07 12:10 – Stage E – Chat & KeepAlive completion
- Documented the Stage E migration: dependency map, checklist, and adapter notes now live in `docs/tasks/done/migration.md`, plus the architecture guide highlights how the realtime observer, history pipeline, and keep-alive client wrap `CapabilitySessionsClient`.
- `RealtimeObserverFeature`, `HistoryPipelineClient`, and `SessionKeepAliveClient` are the only chat-layer adapters and all route exclusively through snapshot/session APIs; the remaining temporary bridge (selection → capability registry) is scheduled for Stage F/G removal.
- Chat root scopes these adapters via dedicated reducers/effects so root/conversation features operate purely on `ProviderSnapshot`/`SessionState`, removing the last traces of legacy descriptors from the KeepAlive/History flows.

## 2025-11-07 06:18 – Realtime inference integration tests
- Added `RealtimeRoutesIntegrationTests` to cover realtime → local facet → inference runner with live capability/inference registries and to assert the legacy guard blocks server-backed providers.
- Updated `LocalMessageFacet` to lease sessions via the attached state connection id and moved response dedupe bookkeeping until after session validation so retries remain possible when the session is initially unavailable.

## 2025-11-04 18:24 – Setup Stage C test coverage
- Added reducer coverage for Ollama and server-backed setup flows (`OllamaSetupFeatureTests`, `ServerBackedSetupFeatureTests`) to exercise session observation success/failure and provider switching.
- Marked Stage C migration checklist as complete now that setup UI/health operate purely via `SetupSessionsClient` streams.

## 2025-11-04 09:51 – SetupSessionsClient live client
- Added `SetupSessionsClient` dependency backed by `CapabilitySessionsClient`, ported list/probe/download helpers, and introduced unit coverage (`SetupSessionsClientTests`).

## 2025-11-02 14:05 – SetupSessionsClient contract
- Captured the Stage C design for `SetupSessionsClient`, outlining API, integration plan, and tests; see `docs/tasks/setup-sessions-client.md`.

## 2025-11-02 12:45 – Selection context session client
- Routed `SelectionContextProvider` through `CapabilitySessionsClient` using `current` on appear and streamed `observe`, updated `SelectionChangeMonitor` to register before-disconnect hooks for LLM resets, and refreshed unit coverage.

## 2025-11-02 11:20 – CapabilitySessionStateRegistry disconnect hooks
- Extended `CapabilitySessionStateRegistry` with capability-scoped state streams and before-disconnect hook orchestration (без публикации `.willDisconnect`), добавили `networkLost` в `SessionDisconnectReason`, и покрыли новые сценарии в `CapabilitySessionStateRegistryTests`.

## 2025-11-02 08:50 – Provider snapshot registry bridge
- Switched `CapabilitySessionRegistry` selection/events to `ProviderSnapshot` and adapted chat/keep-alive clients plus tests to consume snapshots while ensuring legacy session releases continue to work.

## 2025-11-02 05:07 – Session pipeline observers
- Hooked `ChatClient`, `SessionKeepAliveManager`, and `SelectionChangeMonitor` into `CapabilitySessionRegistry.events()` с сохранением существующих fallbackов; добавлены тесты для chat, keep-alive и history.

## 2025-11-02 04:46 – Capability session registry events
- Added `CapabilitySessionRegistry.events()` with descriptor change and `willDisconnect` notifications, exposing them through `CapabilitySessionRegistryClient` and covering with unit tests.

## 2025-11-02 02:21 – Cancel running inference on new message
- When a new user message arrives over websocket, issue a backend cancellation for the active inference before promoting the payload; added regression coverage.

## 2025-11-02 02:10 – History Sync dependency wiring
- Share the `HistorySyncStateClient` instance with SwiftUI dependencies so the first launch no longer crashes when SelectionContextProvider configures history sync.

## 2025-11-02 00:05 – History Sync guard for local server
- Prevent server-backed history sync when the local realtime server is active and share the guard with message submission, plus unit coverage.

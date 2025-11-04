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

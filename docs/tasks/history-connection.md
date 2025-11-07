# Notes (2025-11-07)
- `HistoryClientActor.executeSync` now leases `HistorySession` via `CapabilitySessionsClient.withHistorySession`, plucks the injected `TransportConnection`, and drives `TransportCommand` acks over the same socket the LLM capability owns. This keeps retry windows identical to `SessionPolicy` without round-tripping through legacy realtime helpers.
- `HistorySession` now stores an optional `(any TransportConnection)` and exposes `withTransport(_:)`, so capability sessions can inject the shared executor without introducing new wrapper types.
- `CapabilitySessionRegistry.makeHistoryConnectionPlan` decides whether history should reuse the LLM connection. When selection changes (`updateSelection → ensureHistoryConnection`) the registry tags the resolved session with `.sharedWithLlm` and populates the transport so history sync/replay can latch on immediately.
- `HistoryCapabilityFactory.live` now wires server-backed history providers to real transports via the existing `TransportFactory`, while `CapabilitySessionRegistry` skips that factory entirely when the connection plan indicates we should share the LLM socket (preventing duplicate transports).
- `LlmCapabilityFactory` returns `(capability, transport)` so `CapabilitySessionRegistry` captures the active LLM transport; shared history plans now call `sharedTransportForHistory` to hand the same connection into `HistorySession(mode: .sharedWithLlm)`.
- Server-backed LLM transports are wrapped in `BroadcastingTransportConnection` so multiple consumers (LLM capability, history sync, future observers) can subscribe to the same socket without stealing each other’s events.
- `HistoryClient` no longer depends on `ChatRealtimeClient`: sync and replay now pull the `TransportConnection` from `HistorySession` via `CapabilitySessionsClient`, await a matching ack over the shared stream, and dispatch replay events straight through the transport command channel.
- `RealtimeObserverFeature` listens to `.llm` session states via `CapabilitySessionsClient`, attaches to the shared transport for message events, and drives ChatList through `ConversationCommandsClient`, so both chat list state and history sync are reading from the exact transport pipeline that `LlmSession` owns.
- `RealtimeRoutes` mirrors that contract: WebSocket command handlers work entirely through provider snapshots and `CapabilitySessionsClient` leases, so server-backed conversation commands and history requests never spin their own sockets.
- Coverage: `RealtimeRoutesTests.testRoutesUseLatestProviderAfterSelectionChange` exercises provider swaps on the shared transport, and `RealtimeRoutesIntegrationTests.testServerBackedBaseURLChangeUpdatesSessionState` verifies server-backed baseURL changes propagate through `CapabilitySessionStateRegistry`.
- **Open steps**  
  - [x] Capture shared transports from LLM sessions and route history sync/replay over them.  
  - [x] Move `RealtimeObserverFeature` to capability sessions and shared transport events.  
  - [x] Replace ChatList rename/delete/list commands with `ConversationCommandsClient` in chat conversation flows so realtime echoes aren’t required (see `ValdisTests/ChatListFeatureTests.swift`).  
  - [x] Remove the list-response/list-error delegation between `ChatConversationFeature` and `ChatListFeature`; rely solely on `ConversationsClient` (`ChatRootFeature.swift`, `ChatConversationFeature.swift`).  
  - [x] Drop `chatRealtime` from ChatRoot dependencies and delete `RealtimeConnectionCoordinator`/`ChatRealtimeClient`; the runtime now routes everything through `CapabilitySessionsClient` (`ValdisApp.swift`, removed realtime agent files).  
  - [x] Update ChatRoot/realtime-route docs & tests to describe the capability-session transport contract (`docs/architecture.md`, `docs/tasks/history-connection.md`, `ValdisTests/RealtimeRoutesTests.swift` / `ChatRootSessionCoordinatorTests.swift` already cover the shared executor path).
- **Interface guardrails (locked)**  
  - `HistorySession` grows a `transportConnection: TransportConnection?` property (reusing the existing transport protocol) plus `mode/teardown`; no new wrapper types around the connection.  
  - `CapabilitySessionRegistry` alone decides which connection instance to hand out (shared vs dedicated) by inspecting `ProviderSnapshot`/`connectionType`; no extra registries or caches beyond what already exists.  
  - `HistoryClientActor` only talks to `capabilitySessions.withHistorySession` and, if a connection is present, calls `TransportConnection.send(command:ackTimeout:matcher:)` (or the existing API) directly—no fallbacks to global realtime clients.  
  - `SessionPolicy` stays a single shared value derived up front; connection sharing never creates capability-specific policies or new DI surfaces.

# History Transport Alignment

> Goal: retire `ChatRealtimeClient`/`RealtimeAgent` and run history sync over the exact transport the LLM capability already owns. ✅ Completed 2025-11-07; notes below capture the contract for future features.

## Historical pain (pre-migration)
- `HistoryClient` used `ChatRealtimeClient.emitWithAck`, so shared transport plans still double-connected and retries deviated from `SessionPolicy`.
- Server-backed LLM providers already held live `TransportConnection`s (via `ServerBackedWebSocketConnection`) and marked sessions as `.sharedWithLlm`, yet the history pipeline could not access those executors.
- `ChatListFeature`/`RealtimeObserverFeature` relied on the legacy realtime client for rename/delete/list, forcing duplicate socket usage and coupling UI refreshes to bespoke event streams.

## Plan of record
1. **Trace entry points** *(done)*  
   - Audit `HistoryClientActor.executeSync` and list the primitive ops it needs (send + ack).  
   - Review `HistorySession` and `CapabilitySessionsClient` to confirm when we can share the LLM transport (mode `.sharedWithLlm`) and what we get in noop/http scenarios.

2. **Expose the transport through sessions** *(done)*  
   - When `HistoryConnectionPlan.shareWithLlm == true`, pass the underlying `TransportConnection` (or an adapter) into `HistorySession`.  
   - For noop/http providers, return either `nil` or a tiny executor that immediately resolves.

3. **Rewrite history sync to use capability sessions** *(done)*  
   - Replace `ChatRealtimeClient.emitWithAck` with `capabilitySessions.withHistorySession { … }`.  
   - Form `TransportCommand(.realtime(HistorySyncRequestEvent))` and await the ack via the shared connection.  
   - Keep timeouts/retries aligned with `SessionPolicy`.

4. **Remove global realtime agent** *(done)*  
   - Deleted `RealtimeAgentProtocol`, `RealtimeAgent`, `RealtimeAgentStub`, and `ChatRealtimeClient`.  
   - `ValdisApp` no longer wires the agent or `chatRealtime` dependency; capability sessions supply the shared transport.

5. **Re-home chat list & observers** *(done)*  
   - `ChatListFeature` now issues rename/delete/list through `ConversationCommandsClient`, which bridges to the provider’s `LlmConversationsFacet`.  
   - `RealtimeObserverFeature` observes `.llm` session state via `CapabilitySessionsClient` and subscribes to the shared transport’s `events()` stream to keep ChatList synced with envelope traffic.

6. **Docs & tests** *(done)*  
   - `docs/architecture.md` describes how ChatRoot attaches to the shared transport, and `docs/tasks/history-connection.md` tracks the contract.  
   - `ValdisTests/RealtimeRoutesTests.swift`, `ValdisTests/v2/Root/ChatRootSessionCoordinatorTests.swift`, and `ValdisTests/ChatListFeatureTests.swift` cover the capability-session path without `ChatRealtimeClient`.

Outcome: history, messaging, and future providers all speak through the capability layer; no duplicate sockets, no stub transport, and adding REST-style history becomes tractable.

# Notes (2025-01-??)
- `HistoryClientActor.executeSync` still routes through `ChatRealtimeClient.emitWithAck`, so the history pipeline cannot reach the capability transport even when `HistorySession.mode == .sharedWithLlm`.
- `HistorySession` currently carries only `{ mode, teardown }`; the session object never exposes a `TransportConnection`/executor, meaning `capabilitySessions.withHistorySession` is just a mode check today.
- `CapabilitySessionRegistry.makeHistoryConnectionPlan` already decides whether history should reuse the LLM connection. Sharing begins the moment selection changes (`updateSelection → ensureHistoryConnection`) and the registry tags the resolved session with `.sharedWithLlm`.
- Proposal: extend `HistorySession` so that, when `mode == .sharedWithLlm`, it wraps the underlying `TransportConnection` (or a tiny `sendWithAck` adapter). History sync would then call that executor instead of `ChatRealtimeClient`, keeping retries/timeouts aligned with `SessionPolicy`.
- Near-term simplification: in `CapabilitySessionRegistry.updateSelection` we auto-fill `selection.history` with the server-backed LLM snapshot whenever the user has not chosen a dedicated history provider. This keeps the implementation minimal while setting us up for a real history provider later.
- `HistorySession` now stores an optional `(any TransportConnection)` and exposes `withTransport(_:)`, so capability sessions can inject the shared executor without introducing new wrapper types.
- `HistoryCapabilityFactory.live` now wires server-backed history providers to real transports via the existing `TransportFactory`, while `CapabilitySessionRegistry` skips that factory entirely when the connection plan indicates we should share the LLM socket (preventing duplicate transports).
- `LlmCapabilityFactory` returns `(capability, transport)` so `CapabilitySessionRegistry` captures the active LLM transport; shared history plans now call `sharedTransportForHistory` to hand the same connection into `HistorySession(mode: .sharedWithLlm)`.
- Server-backed LLM transports are wrapped in `BroadcastingTransportConnection` so multiple consumers (LLM capability, history sync, future observers) can subscribe to the same socket without stealing each other’s events.
- `HistoryClient` no longer depends on `ChatRealtimeClient`: sync and replay now pull the `TransportConnection` from `HistorySession` via `CapabilitySessionsClient`, await a matching ack over the shared stream, and dispatch replay events straight through the transport command channel.
- `RealtimeObserverFeature` now listens to `.llm` session states via `CapabilitySessionsClient`, attaches to the shared transport for message events, and drives ChatList through `ConversationCommandsClient`, which routes rename/delete/list commands to the provider’s `LlmConversationsFacet` instead of the legacy realtime client.
- **Open steps**  
  - [x] Capture shared transports from LLM sessions and route history sync/replay over them.  
  - [x] Move `RealtimeObserverFeature` to capability sessions and shared transport events.  
  - [ ] Replace ChatList rename/delete/list commands with `ConversationCommandsClient` in chat conversation flows so realtime echoes aren’t required.  
  - [ ] Remove the list-response/list-error delegation between `ChatConversationFeature` and `ChatListFeature`; rely solely on `ConversationsClient`.  
  - [ ] Drop `chatRealtime` from ChatRoot dependencies and delete `RealtimeConnectionCoordinator`/`ChatRealtimeClient` once no features depend on them.  
  - [ ] Update remaining docs/tests (ChatRoot, realtime routes) to reflect the capability-session transport contract.
- **Interface guardrails (locked)**  
  - `HistorySession` grows a `transportConnection: TransportConnection?` property (reusing the existing transport protocol) plus `mode/teardown`; no new wrapper types around the connection.  
  - `CapabilitySessionRegistry` alone decides which connection instance to hand out (shared vs dedicated) by inspecting `ProviderSnapshot`/`connectionType`; no extra registries or caches beyond what already exists.  
  - `HistoryClientActor` only talks to `capabilitySessions.withHistorySession` and, if a connection is present, calls `TransportConnection.send(command:ackTimeout:matcher:)` (or the existing API) directly—no fallbacks to global realtime clients.  
  - `SessionPolicy` stays a single shared value derived up front; connection sharing never creates capability-specific policies or new DI surfaces.

# History Transport Alignment

> Goal: retire `ChatRealtimeClient`/`RealtimeAgent` and run history sync over the exact transport the LLM capability already owns.

## Current pain
- `HistoryClient` sends `history.syncConversation` via `ChatRealtimeClient`, but the runtime wires that client to `RealtimeAgentStub`, so every sync logs `connection_unavailable`.
- Server-backed LLM providers already hold a live `TransportConnection` (via `ServerBackedWebSocketConnection`) and optionally share it with history (`HistorySession.Mode.sharedWithLlm`), yet the history pipeline cannot access it.
- `ChatListFeature`/`RealtimeObserverFeature` also rely on `ChatRealtimeClient`, making it harder to introduce non-WebSocket providers or align retries with capability sessions.

## Plan of record
1. **Trace entry points**  
   - Audit `HistoryClientActor.executeSync` and list the primitive ops it needs (send + ack).  
   - Review `HistorySession` and `CapabilitySessionsClient` to confirm when we can share the LLM transport (mode `.sharedWithLlm`) and what we get in noop/http scenarios.

2. **Expose the transport through sessions**  
   - When `HistoryConnectionPlan.shareWithLlm == true`, pass the underlying `TransportConnection` (or an adapter) into `HistorySession`.  
   - For noop/http providers, return either `nil` or a tiny executor that immediately resolves.

3. **Rewrite history sync to use capability sessions**  
   - Replace `ChatRealtimeClient.emitWithAck` with `capabilitySessions.withHistorySession { … }`.  
   - Form `TransportCommand(.realtime(HistorySyncRequestEvent))` and await the ack via the shared connection.  
   - Keep timeouts/retries aligned with `SessionPolicy`.

4. **Remove global realtime agent**  
   - Delete `RealtimeAgentProtocol`, `RealtimeAgent`, `RealtimeAgentStub`, and `ChatRealtimeClient`.  
   - Update `ValdisApp` to drop the agent/connection manager wiring entirely.

5. **Re-home chat list & observers**  
   - `ChatListFeature` should send rename/delete/list through existing `ServerBackedConversationsFacet` / capability clients instead of `chatRealtime`.  
   - `RealtimeObserverFeature` can observe session events via `CapabilitySessionsClient.observe(.llm)` and storage listeners rather than a bespoke websocket stream.

6. **Docs & tests**  
   - Update `docs/architecture/history.md` and `docs/new.md` to describe the shared-transport contract.  
   - Rewrite history/chat tests to mock capability sessions or transport connections, removing `ChatRealtimeClient` fixtures.

Outcome: history, messaging, and future providers all speak through the capability layer; no duplicate sockets, no stub transport, and adding REST-style history becomes tractable.

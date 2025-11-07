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

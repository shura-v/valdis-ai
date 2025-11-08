# Severe Bugs

## Health overlay + reconnect badge drift
- Health check overlay only subscribes to `SetupSessionsClient.observe` while the sheet is open. After closing, state freezes even if LLM reconnects, so the badge + overlay stay red until the user explicitly reopens it.
- Toolbar reconnect badge reads `ChatConversationFeature.State.connectionState`, which may never flip back to `.connected` if the chat reducer cancelled its stream. Meanwhile capability sessions already report `connected`, so the two surfaces contradict each other.
- Outcome: after a successful reconnect the badge keeps blinking, health overlay still shows the old error, and users think the app is still offline.

### План фикса
- [x] CapabilitySessionStateRegistry получает прямой сигнал от транспорта о `connected/disconnected`, обновляет `SessionState.phase` и распространяет причины ошибок, покрыто тестами.
- [x] ChatRootFeature держит единый observer за `capabilitySessions.observe(.llm)` и рассылает унифицированный `SessionConnectivity` в чат и список вместо локальных флагов.
- [x] ChatConversationFeature на `connected` автоматически запускает history sync/flush, сбрасывает `hasRequestedPrimarySync`, а на `connecting/failed` помечает состояние как stale; сценарии покрыты тестами.
- [x] ChatListFeature слушает тот же `SessionConnectivity`, при переходе в `connected` автозагружает список, при потере связи инвалидирует кэш и отменяет pending запросы, тест покрывает offline→reconnect.
- [x] MainView и SetupHealthCheckFeature используют `SessionState` из capability observer (badge/overlay больше не завязаны на локальные флаги, health overlay всегда в онлайне и актуализируется даже закрытым).

## Missing conversation.item events on client
- Server logs show `RealtimeEventEmitter` emitting `conversation.item.added` and `conversation.updated` for connection `4C746CA0-...`, but the client never logs `Transports.ServerBackedWebSocket inbound` for those events.
- Without the event, `ServerBackedMessageFacet.handleMessageCreated` never runs, temp messages remain unpromoted, and the chat UI never shows the assistant response even though durable storage contains it.
- Needs investigation whether the broadcaster is wiring the right connection IDs or the client unsubscribes when sharing history transports.

## Chat view hides history when transport fails
- While the session is disconnected the chat panel only shows the error banner and hides existing SwiftData messages. Users lose context even though messages are present locally.
- `ChatConversationView` relies on reducer state to provide `messages`. When connection is down, reducer surfaces `.error` and no list, so the view renders “No response from server” instead of local history.
- Combined with the stuck connection state, this leaves users staring at an empty view with no way to resend.

## Connection state never rerenders dependent UI
- Multiple components read connection status independently (MainFeature’s `llmSessionState`, chat reducer’s `connectionState`, health overlay’s derived status). They drift out of sync and none of them re-render other surfaces (sidebar badge, overlay, chat list) when the transport actually recovers.
- Fix requires a single source of truth from `CapabilitySessionStateRegistry` and broadcasting state changes to all dependent reducers/views.

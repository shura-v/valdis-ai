## Connected mode migration

### Context
Мы больше не рассматриваем history как самостоятельную capability. Вместо этого приложение работает в двух режимах:
- **connected** — выбран server-backed LLM c валидным endpoint, поднимаем единственное realtime-соединение и через него гоняем inference/history/conversation команды;
- **local** — любой другой провайдер, работаем поверх HTTP/локальных репозитариев без websocket.

Текущая документация про “Selection → Transport → Session” устарела: она толкала нас на дублирование транспорта и шаринг History ↔ LLM. Ниже фиксируем новый план, чтобы все фичи мигрировали на единый connection controller.

### Архитектура
1. **Mode detector** — SelectionFeature сама сообщает о смене LLM выбора в связанный controller. Если провайдер `serverBacked && has endpoint`, включаем `AppConnectivityMode.connected`, иначе `local`.
2. **ConnectedSessionController** — actor с единственным `ServerBackedWebSocketConnection` (через `BroadcastingTransportConnection`) + фасеты (`ServerBackedMessageFacet`, `ConversationCommands`, history sync). Именно он публикует текущее состояние соединения для UI.
3. **CapabilityPipeline already removed** — слой `CapabilityPipelineFeature`/`CapabilityTransportClient`/`CapabilityPipelineState/Mirror` удалён, так что transport lifecycle целиком переезжает в controller, а selection снапшоты остаются в SelectionFeature. `SelectionObservationClient` можно оставить, но не делать обязательным.
4. **UI flows** — ConversationList/Chat/History слушают controller: в `connected` режиме получают realtime, в `local` — читают локальное состояние/HTTP. Никакого шаринга history ↔ LLM внутри клиента.
5. **Legacy cleanup** — удалить все ссылки на docs/tasks/history-connection.md (уже в done), обновить AGENTS/codestyle и убрать артефакты pipeline из кода.

### Checklist
- [ ] Ввести `AppConnectivityMode` (local/connected) и переключать его при смене LLM selection.
- [ ] Реализовать `ConnectedSessionController` (создание websocket, `BroadcastingTransportConnection`, teardown).
- [ ] Переподключить `ConversationCommandsClient`, `HistoryClient`, `ServerBackedMessageFacet` к новому контроллеру.
- [ ] Удалить `.history` из `Capability`, SelectionState и связанных областей (если ещё осталось).
- [ ] Переработать UI (ConversationList/Chat) под два режима; временный разрыв допускается.
- [ ] Обновить документацию (`docs/architecture.md`, `AGENTS.md`, чеклисты) под connected/local подход.

# Conversation facets

## Контекст
- В message-фасетах есть четкое разделение: server-backed шлет команды на сервер, local рассылает события клиентам.
- Для conversation-фасетов локальный путь сейчас фактически `noop`, а локальные операции обходят фасет.
- `RealtimeRoutes` содержит логику, которую логичнее держать в local-facet (если провайдер client-authority).

## Задачи
- [ ] Добавить `LocalConversationsFacet`, который рассылает `conversation.updated` и `conversation.deleted` через `RealtimeEventEmitting`.
- [ ] Расширить `RealtimeEventEmitting` методом для `conversation.deleted`.
- [ ] Перевести client-authority ветку `ConversationCommandsClient` на `LocalConversationsFacet`.
- [ ] Упростить `RealtimeRoutes`, убрав хвосты, которые станет делать `LocalConversationsFacet`.

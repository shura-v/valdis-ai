# History Capability Migration

> Цель: перевести history на поток, описанный ниже (Phase 1–5), полностью уйдя от legacy-путей. Это часть общего плана по новому флоу работы с capability-сессиями и выпиливанию старой оркестрации; все дальнейшие задачи истории сверяются с этим документом как с эталоном целевого поведения.
>
> **Любые новые реализации history не должны ссылаться на `ChatShellPrototype`, `HistoryProviderFactory` и dispatcher-уровень. Эти компоненты считаются легаси и удаляются после завершения миграции.**

## Phase 1 – Вход в беседу
- **Избавляемся от старой оркестрации — все вызовы history идут через новый поток.**
- `ChatConversationFeature` получает `conversationID` от навигации и сразу вызывает `history.syncConversation(conversationID)`.
- В том же эффекте (или при подписке UI) включается поток `history.observeConversation(conversationID)`, чтобы экран строился по готовым снапшотам без локального `ChatShell`.

## Phase 1.5 – Доступность history-сессии
- **Реестр сам публикует «noop» сценарии, отдельные проверки server-backed не нужны.**
- `CapabilitySessionRegistry` создаёт history-сессию только когда у провайдера есть отдельный runtime или он делит подключение с LLM; для локальных провайдеров сессия не поднимается вовсе, а в `SessionState` летит `phase = .noop`.
- `HistoryClient` в Phase 2 сначала смотрит `sessions.observe(.history)` — если состояние `phase = .noop` либо сессия отсутствует, поток завершается `willHydrate → didHydrate` и дальше не запускает синк.

## Phase 2 – HistoryClient: синк
- **Избавляемся от старой оркестрации — синк целиком внутри HistoryClient.**
- Синхронизируем только текущую (видимую) беседу. Как только пользователь уходит с экрана, незавершённый синк отменяется; при возвращении `ChatConversationFeature` повторно вызывает `history.syncConversation(id)`.
- После смены провайдера или `baseURL` курсоры этого провайдера считаются недействительными. Локальный durable-слой остаётся, но последующий `syncConversation` выполняется как полный.
- При вызове `syncConversation(id)`:
  - Вызывает `sessions.withHistorySession(id)` (awaiter даёт историческую capability); если сессия отсутствует, состояние `SessionState.phase == .noop` или capability не запущена, поток завершается немедленно `willHydrate → didHydrate`.
  - Собирает локальный durable-дифф (если записей нет, формирует запрос с пустым `lastSyncAt`, запуская полный sync) и формирует `HistorySyncRequestEvent` с `request_id/conversation_id/cursor` (поле `messages` — только durable).
  - Отправляет `emitWithAck` с таймаутом из `SessionPolicy`. Ошибки `connectionUnavailable`/`timeout` приводят к завершению синка без повторной постановки — следующее открытие экрана инициирует новый запрос.
  - Получив `HistorySyncResponseEvent`, батчит upsert в durable storage и сохраняет курсор через `historyState.saveCursor(response.cursor)`. Темпы не трогаем.
  - Возвращает управление, UI не вмешивается.

## Phase 3 – Live events
- **Избавляемся от старой оркестрации — live-поток приходит прямиком из HistoryClient.**
- `HistoryClient` подписан на `sessions.observe(.history)` и обрабатывает события:
  - `.connected`: если на экране есть активная беседа, повторяем `syncConversation` для неё.
  - `.disconnected`: завершаем текущие операции; повторного запуска не требуется, пока пользователь не откроет беседу заново.
  - `.message(event)`: сразу применяем в storage (conversation/message mutations); при `.cursor_advanced` двигаем курсор.
- Для UI предоставляем `history.observeConversation(id) -> AsyncStream<HistoryEvent)`: актор читает storage (`StorageClient.historyStream(conversationID)`) и ретранслирует события. `ChatShellPrototype` больше не нужен.

## Phase 4 – Дополнительные детали
- **Избавляемся от старой оркестрации — никаких внешних диспетчеров и shell'ов.**
- `HistoryClient` следит за сменой провайдера через `sessions.observe(.history)` или внешний хук: если capability перестала быть server-backed либо сменился endpoint, отменяем текущий синк, сбрасываем курсор и ждём следующего открытия экрана.
- При смене server-backed endpoint локальные durable-беседы не удаляются: при следующем открытии произойдёт полный history-sync уже к новому серверу.
- `ChatRoot.SessionCoordinator` после успешного server-backed lifecycle вызывает только `history.syncConversation(id)`; никаких `.history(.attach/.detach)`.
- `HistorySyncRequestDispatcher` растворяется внутри `HistoryClient`; логика ack/waiter остаётся акторной, но скрытой.
- В `HistorySyncRequestDispatcher` осталось одно легаси-место — отправка темпов вместе с history-sync. Оно держится только ради старого клиента и будет удалено в Phase 5 после перевода UI на новый history-пайплайн.
- После переноса live-потока и удаления `ChatShellPrototype` выпиливаем `HistoryProviderFactory` из `DependencyValues` и переводим вызовы на прямой API HistoryClient.
- Документация (`docs/new.md`) описывает новый API: `HistoryClient.syncConversation`, `HistoryClient.observeConversation`, `HistoryClient.handleRealtimeEvent`, `sessions.observe(.history)`.

## Phase 5 – Результат
- **Избавляемся от старой оркестрации — новый history-пайплайн полностью заменяет legacy.**
- Повторный заход пользователя в беседу всегда даёт свежий снапшот, даже после смены провайдера или потери соединения.
- `observeConversation` избавляет UI от ручной проекции истории.
- Разделение durable history и темпов убирает temp-менеджмент из UI и снижает вероятность гонок.

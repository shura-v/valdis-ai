# History Capability Migration

> Цель: перевести history на новый поток (Phase 1–5), полностью отключив legacy-оркестрацию.
> Любые новые реализации history не должны ссылаться на `ChatShellPrototype`, `HistoryProviderFactory` и dispatcher-уровень.

## Контекст и зависимости
- Базовый контракт sync/inference описан в `docs/architecture/inference.md` и `docs/architecture/history.md`.
- Durable ↔ temp разделение зафиксировано в `docs/tasks/done/history-durable-sync.md`.
- Stage B общего плана (`docs/tasks/done/migration.md`) считается выполненным, когда все фазы ниже закрыты.

## Обзор фаз
1. **Phase 1 — Вход в беседу**: UI и HistoryClient работают через новый pipeline без `ChatShell`.
2. **Phase 1.5 — Доступность сессии**: CapabilitySessionRegistry публикует состояние history capability; `.noop` замещает legacy проверки.
3. **Phase 2 — Синхронизация**: HistoryClient самостоятельно инициирует sync, хранит курсоры и управляет durable storage.
4. **Phase 3 — Live events**: live-поток приходит напрямую из HistoryClient; UI слушает storage без посредников.
5. **Phase 4 — Доп. инварианты**: переключение провайдеров, baseURL и lifecycle целиком под контролем HistoryClient.
6. **Phase 5 — Результат**: новый pipeline полностью заменяет legacy.

Для каждой фазы ниже указаны цели, ключевые действия и критерии готовности.

### Phase 1 — Вход в беседу
**Goal**: избавиться от старой оркестрации при открытии разговора.

**Implementation**
- `ChatConversationFeature` получает `conversationID` от навигации и немедленно вызывает `history.syncConversation(id)`.
- UI строит список сообщений, читая storage напрямую; дополнительных history-обёрток (`ChatShellPrototype`, dispatcher) не остаётся.

**Done when**
- Открытие любой беседы всегда инициирует `syncConversation` через новый pipeline.
- UI рендерит историю напрямую из storage, без дополнительных dispatcher'ов и `observeConversation`.

### Phase 1.5 — Доступность history-сессии
**Goal**: capability registry сам сообщает о готовности history, отдельные проверки server-backed не нужны.

**Implementation**
- `CapabilitySessionRegistry` создаёт history-сессию только когда провайдер требует отдельного runtime или делит подключение с LLM.
- Для локальных провайдеров history-сессия не поднимается; в `SessionState` публикуется `phase = .noop`.
- `HistoryClient` проверяет состояние capability перед запуском `syncConversation`; отсутствие capability приводит к немедленному завершению с результатом `.skipped`.

**Done when**
- Registry корректно публикует состояние `.noop` и lifecycle хук `beforeDisconnect` на history capability.
- Любой вызов `syncConversation` корректно завершается, если history capability недоступна.

### Phase 2 — HistoryClient: синк
**Goal**: переместить синк полностью внутрь HistoryClient и следовать durable/command разделению.

**Implementation**
- Синхронизируется только активная беседа; уход пользователя отменяет незавершённый sync.
- При `syncConversation(id)` HistoryClient:
  - вызывает `sessions.withHistorySession(id)`; если capability отсутствует или `phase == .noop`, завершает поток `willHydrate → didHydrate`.
  - Собирает локальный durable-дифф (`HistoryState.lastSyncAt` → `HistorySyncRequest.messages`). TempMessage не сериализуются.
  - Формирует `HistorySyncRequestEvent` с `request_id/conversation_id/cursor` и отправляет его через `emitWithAck` с таймаутом из `SessionPolicy`.
  - Обрабатывает ошибки `connectionUnavailable`/`timeout`, завершая sync без повторной постановки; следующий вход инициирует новый запрос.
  - Получив `HistorySyncResponseEvent`, батчит upsert в durable storage и сохраняет курсор (`historyState.saveCursor(response.cursor)`).
- После смены провайдера или `baseURL` HistoryClient сбрасывает курсор и выполняет полный sync.

**Done when**
- В pipeline нет внешних dispatcher'ов (`HistorySyncRequestDispatcher`, `HistoryProviderFactory`).
- Курсор и durable storage обновляются только HistoryClient'ом.

### Phase 3 — Live events
**Goal**: live-поток поступает напрямую из HistoryClient, UI слушает storage.

**Implementation**
- `HistoryClient` получает уведомления о состоянии history capability и при необходимости повторяет `syncConversation` для активной беседы.
- Все live-изменения попадают в storage напрямую; UI подписывается на собственные storage-стримы (SwiftData/CoreData) без `observeConversation`.

**Done when**
- UI не использует legacy dispatcher'ы и Shell; единственный источник truth — storage и статус `syncConversation`.

### Phase 4 — Дополнительные инварианты
**Goal**: HistoryClient контролирует смену провайдера, endpoint и cleanup.

**Implementation**
- HistoryClient отслеживает смену провайдера через `sessions.observe(.history)` или внешний хук.
- При смене server-backed endpoint курсор сбрасывается; при следующем открытии выполняется полный sync.
- `ChatRoot.SessionCoordinator` после успешного server-backed lifecycle вызывает только `history.syncConversation(id)`; никаких `.history(.attach/.detach)`.
- Ack/waiter-логика входит в актор HistoryClient; `HistorySyncRequestDispatcher`, `HistoryProviderFactory` и `ChatShellPrototype` удалены.
- Durables и temp разделены: temp-хранилище очищается после server-backed ответа, темпы не форвардятся через dispatcher.

**Done when**
- Смена провайдера или baseURL не требует ручного вмешательства UI.
- Темпы и durable history не пересекаются.

### Phase 5 — Результат
**Goal**: новый history-пайплайн полностью заменяет legacy.

**Expected state**
- Повторный вход в беседу даёт актуальный снапшот истории, включая смену провайдера и восстановление соединения.
- Поверх storage строится UI без дополнительных history-потоков.
- Разделение durable history и темпов исключает temp-менеджмент из UI и снижает гонки.

## Validation
- Интеграционный сценарий: новая база → открытие беседы → sync подтягивает durable, temp уходят отдельно.
- Потеря и восстановление соединения не приводит к повторным temp и не ломает курсор.
- Смена endpoint вынуждает полный sync, после которого `lastSyncAt` соответствует серверу.

## Cleanup
- Удалены `ChatShellPrototype`, `HistoryProviderFactory`, `HistorySyncRequestDispatcher`, legacy dispatcher'ы.
- Хуки `beforeDisconnect` и `CapabilitySessionsClient` используются как единственный источник truth о доступности history capability.

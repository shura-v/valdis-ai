# Phase 5 — Feature migration (Selection → Root → List → Conversation)

## Контекст и уровень работ
- Фаза 5 продолжает миграцию на стек `v2`, описанный в `docs/session-migration-plan.md`, но остаётся внутри существующих TCA-фич без изменения SwiftUI-компонентов. Меняем зависимости, маршрутизацию событий, сторедж и структуру `ViewState`, сохраняя верстку и тексты.
- Работаем на уровне редьюсеров, клиентов и `Dependencies`. `ViewState` можно и нужно расширять для подгрузки данных и состояния, но любые обновления подаются через существующие сторы; сами SwiftUI-компоненты и тексты не меняем.
- Основной ориентир по артефактам и контрактам — `docs/tasks/v2-phase4.md`; Phase 5 опирается на уже реализованные storage alignment и history sync.

## Цель фазы
- Поэтапно переключить пользовательский поток (Selection → Root → List → Conversation) на новую сессию и сторедж без отката к предыдущим шагам. Каждая подсекция завершает свой онбординг прежде чем стартует следующая, что уменьшает бэктрекинг.
- Поддержать единый inference-flow: подготовка запроса, запуск `LlmSession`, приём событий, промоушен в сторедж и обновление состояния UI.

## Подфазы

### 1. Selection (Onboarding / Settings / SetupHealthCheck)
- Перенастроить Selection-флоу на `v2` клиентов (`ChatSelectionClient`, `ModelProvisioningRouter`) и переиспользовать его в трёх местах: экран Onboarding, окно Settings и SetupHealthCheck. Логика одна, отличия только в UI-обёртке.
- Перенаправить запросы списка моделей через `ServerBackedHistoryProvider`/`ModelProvisioningRouter`, используя storage alignment из Phase 4; для History provider явно фиксируем: ручной настройки нет, выбор делается автоматически по платформенным дефолтам.
- В `SelectionBootstrapper` первым действием вызвать `ensureHistorySelection()` и установить `.serverBacked`, чтобы Selection во всех точках входа стартовал с единым провайдером истории без потребности в ручной конфигурации.
- Закрыть все legacy-зависимости (`RealtimeProviderListService` и т.п.), оставив лишь адаптеры, которые работают поверх `v2`.
- Чекпойнт: Selection повторно используется в Settings без форков логики; выбор модели в онбординге/настройках/health check опирается только на `v2` клиентов, курсоры загрузки моделей читаются и записываются через историю синка.

### 2. Root (Session bootstrapping)
- Подключить `RootFeature` к `SessionRegistry` (`docs/session-migration-plan.md`, Phase 3), гарантируя, что создание и уничтожение корневой сессии проходит через `v2` фабрики.
- Перенести запуск гидратации/подписок на строгую последовательность `attach → hydrate → flush → subscribe`, не трогая UI. Root отвечает за корректную настройку `HistorySyncStateClient` и покрывается тестами, которые проверяют использование `CancelID.history`.
- Чекпойнт: Root-редьюсер инициирует attach/hydrate/flush/subscribe без обращения к legacy сервисам; отмена Root-скоупа завершает `SessionRegistry` подписки.

### 3. List (History surface)
- Обновить редьюсер списка разговоров так, чтобы чтение шло через объединённые выборки `Temp + Durable`, подготовленные Phase 4. Вью продолжает читать `ViewState`, поэтому изменения ограничиваются хранилищем и зависимостями.
- Провести миграцию клиентов списка (`ConversationsClient`, `ChatWorkflowClient`) на `v2` storage APIs, сохраняя порядок `(createdAt, id)` и фильтрацию дублей по `(updatedAt, id)`.
- Чекпойнт: листинги не обращаются к legacy `Workflow*` напрямую, все операции идут через клиентов, которые уже знают про storage alignment и history sync; `WorkflowStorageClient` остаётся single-writer и используется всеми фичами `v2`.

### 4. Conversation (Runtime session)
- Подключить редьюсер активного разговора к `LlmSession`/`ServerBackedQueue`, обеспечив, что входящие события проходят через `AsyncStream<LlmSessionEvent>`.
- Убедиться, что промоушены сообщений выполняются в транзакциях из Phase 4, курсоры history sync двигаются только после подтверждения.
- Консолидировать обработку ошибок и retry на уровне `SessionPolicy`, не изменяя UI. Если требуется fallback, он реализуется локальным адаптером внутри Conversation-фичи, без фичфлагов и только аддитивно.
- Чекпойнт: активный диалог полностью работает на `v2`, legacy-слой присутствует только как локальный адаптер.

### Подфаза: Inference flow (сквозной контроль)
- Задокументировать и реализовать единый поток инференса, охватывающий все подсекции: формирование запроса (Selection), запуск сессии и гидратация (Root), отображение истории (List), приём/промоушен событий (Conversation).
- Фиксируем дисциплину событий: `message.created → response.created → response.completed | response.failed | response.cancelled`. Новый `message.created` для Conversation немедленно отменяет текущий инференс через `CancelID.llmStream(conversationID)` и запускает новый поток после подтверждённой отмены.
- Прописать гарантии по конкурентности: все коллбеки `@Sendable`, `AsyncStream` создаётся с `bufferingOldest`, не передавать non-`Sendable` через `await`, терминальные `response.cancelled` и `.error` завершают стрим ровно одним `finish()`.

## Чек-лист готовности
- [ ] Selection-флоу использует только `v2` клиентов, переиспользуется в Settings и не тянет legacy сервисы.
- [ ] Root-редьюсер создаёт и уничтожает сессии через `SessionRegistry`, гидратация повторяет контракт `attach → hydrate → flush → subscribe`.
- [ ] List-фича читает историю через объединённое хранилище и держит порядок `(createdAt, id)` без дублей; `WorkflowStorageClient` остаётся single-writer.
- [ ] Conversation-фича потребляет `AsyncStream<LlmSessionEvent>`, выполняет промоушены и обновляет курсоры в соответствии с Phase 4/History sync; fallback реализован локальным адаптером без фичфлагов.
- [ ] Инференс-поток документирован и покрыт интеграционными тестами, подтверждён порядок событий и дисциплина отмен.
- [ ] Конкурентность проверена по `docs/codestyle.md`: коллбеки `@Sendable`, `AsyncStream(bufferingOldest:)`, non-`Sendable` значения не переходят через `await`, терминальные `response.cancelled` и `.error` завершают стрим одним `finish()`.
- [ ] Без фичфлагов.
- [ ] Inference event order соблюдён: `message.created → response.created → response.completed | response.failed | response.cancelled` (подтверждено тестами).
- [ ] Non-blocking send: отправка не блокируется; новое сообщение отображается сразу, даже пока идёт отмена.
- [ ] Single active response: новый `message.created` отменяет прежний инференс `CancelID.llmStream(conversationID)`; отменённый поток завершается `response.cancelled → finish()` без вторичных событий.
- [ ] Storage дисциплина при отмене: временные сообщения ассистента не промоутятся; очистка темпов выполняется транзакционно.
- [ ] Никогда не два стрима одновременно для одного conversation (гарантия на уровне акторов/сессии).

## Что проверить тестами
- Rapid-fire: три быстрых отправки подряд дают последовательность `response.cancelled` для первых двух, активен только третий стрим; нет дублей и интерливинга токенов.
- Non-blocking UX: кнопка отправки всегда активна, новое пользовательское сообщение появляется мгновенно, даже если отмена предыдущего ещё идёт.
- Termination semantics: предыдущий стрим выдаёт ровно один терминальный `response.cancelled` и `finish()`, дальнейшие события игнорируются; `.error` также единичен и закрывается `finish()`.
- Promotion/cursor: при отмене ассистента сообщения не промоутятся, курсор истории продвигается только по подтверждённым сервером событиям.
- Sendable/CancelID дисциплина: все колбэки помечены `@Sendable`, используется `AsyncStream(bufferingOldest: ...)`, повторное использование `CancelID.llmStream` гасит предыдущий поток без утечек.

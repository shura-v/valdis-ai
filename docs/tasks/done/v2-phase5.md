# Phase 5 — Feature migration (Selection → Root → List → Conversation)

## Контекст и уровень работ
- Фаза 5 продолжает миграцию на стек `v2`, описанный в `docs/done/session-migration-plan.md`, но остаётся внутри существующих TCA-фич без изменения SwiftUI-компонентов. Меняем зависимости, маршрутизацию событий, сторедж и структуру `ViewState`, сохраняя верстку и тексты.
- Работаем на уровне редьюсеров, клиентов и `Dependencies`. `ViewState` можно и нужно расширять для подгрузки данных и состояния, но любые обновления подаются через существующие сторы; сами SwiftUI-компоненты и тексты не меняем.
- Основной ориентир по артефактам и контрактам — `docs/done/v2-phase4.md`; Phase 5 опирается на уже реализованные storage alignment и history sync.

## Цель фазы
- Поэтапно переключить пользовательский поток (Selection → Root → List → Conversation) на новую сессию и сторедж без отката к предыдущим шагам. Каждая подсекция завершает свой онбординг прежде чем стартует следующая, что уменьшает бэктрекинг.
- Поддержать единый inference-flow: подготовка запроса, запуск `LlmSession`, приём событий, промоушен в сторедж и обновление состояния UI.

## Подфазы

> Тестирование обязательно для всех фич, которые меняются или создаются в рамках фазы: Selection (включая Onboarding/Settings/SetupHealthCheck), Root, List, Conversation. Каждый этап сопровождаем добавлением или обновлением модульных/интеграционных тестов, фиксирующих новые зависимости и сценарии happy-path/ошибок согласно `docs/tests.md`.

### 1. Selection (Onboarding / Settings / SetupHealthCheck)
- Перенастроить Selection-флоу на `v2` клиентов (`ChatSelectionClient`, `ModelProvisioningRouter`) и переиспользовать его в трёх местах: экран Onboarding, окно Settings и SetupHealthCheck. Логика одна, отличия только в UI-обёртке.
- Запросы списка моделей идут только через `ModelProvisioningRouter`, прогресс и загрузки отображаются по `ProvisionEvent`/`InstallableResource`; `ServerBackedHistoryProvider` не участвует в выборе модели и фиксирует лишь источник истории.
- В `SelectionBootstrapper` сначала проставить дефолты для LLM (профиль модели, параметры инференса), затем вызвать `ensureHistorySelection()` и применить правило: `history = (providerKind == .serverBacked && connectionType == .remote && !isLoopback(baseURL)) ? .serverBacked : .local`. Гард исключает loopback из серверного режима и покрывается тестом, Selection во всех точках входа стартует с согласованными настройками без ручного вмешательства.
- При смене LLM или history провайдера SelectionContext сбрасывает `sync/state.json` и инициирует повторную синхронизацию списка и активного разговора; при серверном провайдере история автоматически повторно синхронизируется при переподключении и после активации приложения.【F:Valdis/Core/Presentation/Selection/SelectionChangeMonitor.swift†L9-L155】【F:Valdis/Core/Presentation/Selection/SelectionContextProvider.swift†L20-L197】 _(В обновлённом плане сброс очищает SwiftData конфигурацию `historySyncState`.)_
- Закрыть все зависимости от провайдерского слоя v1 (`RealtimeProviderListService` и т.п.), оставив лишь адаптеры, которые работают поверх `v2`.

#### 1.1 Onboarding (InitialSetup + CapabilitySetupView)
- Обновить `CapabilitySetupFeature` и вложенные step views так, чтобы они брали данные и прогресс только из `ModelProvisioningRouter`, публикуя единый `SelectionContext` для последующего переиспользования в Settings.
- Перенести валидации и переходы между шагами на `SelectionContext` и новые provisioning события, убедившись, что completion `InitialSetupFeature` возвращает целостный снапшот выбора.

#### 1.2 Settings (SetupTabsView)
- Подключить `SetupTabsView` и связанные редьюсеры к тому же `SelectionContext`, что и онбординг, исключив дублирование логики и сохранив различия только в обёртках SwiftUI.
- Проверить работу на macOS/iOS, чтобы табы корректно получают provisioning прогресс и статус history guard без отдельных сторы.

#### 1.3 SetupHealthCheck
- Переписать `SetupHealthRunner` на `ModelProvisioningRouter` и новые selection клиенты, обеспечив, что health check читает те же снапшоты, что и основное приложение.
- В тестах зафиксировать последовательность `ProvisionEvent` и корректную синхронизацию с bootstrapper'ом, используя `SetupSessionsClient` и не поднимая переходные провайдеры v1.

- Чекпойнт: Selection повторно используется в Settings без форков логики; выбор модели и прогрессы в онбординге/настройках/health check опираются только на `v2` клиентов. История синхронизируется позже (Root/List), поэтому Selection не читает и не пишет курсоры.

### 2. Root (Session bootstrapping)
- Подключить `RootFeature` к `CapabilitySessionStateRegistry` (`docs/done/session-migration-plan.md`, Phase 3), гарантируя, что создание и уничтожение корневой сессии проходит через `v2` фабрики.
- Перенести запуск гидратации/подписок на строгую последовательность `attach → hydrate → flush → subscribe`, не трогая UI. Root отвечает за корректную настройку `HistorySyncStateClient` и покрывается тестами, которые проверяют использование `CancelID.history`.
- Вставка шага `reconcile(up)` между `hydrate` и `flush`, поднимающая локальные `create/edit/delete`, перенесена в Bidirectional phase (см. `docs/tasks/sync-and-inference.md`). Phase 5 ограничивается подтверждением последовательности `attach → hydrate → flush → subscribe` и повторным использованием `CancelID.history`.
- Чекпойнт: Root-редьюсер инициирует attach/hydrate/flush/subscribe без обращения к сервисам слоя v1; отмена Root-скоупа завершает `CapabilitySessionStateRegistry` подписки.

### 3. List (History surface)
- Обновить редьюсер списка разговоров так, чтобы чтение шло через объединённые выборки `Temp + Durable`, подготовленные Phase 4. Вью продолжает читать `ViewState`, поэтому изменения ограничиваются хранилищем и зависимостями.
- Провести миграцию клиентов списка (`ConversationsClient`, `ChatClient`) на `v2` storage APIs, сохраняя порядок `(createdAt, id)` и фильтрацию дублей по `(updatedAt, id)`.
- Чекпойнт: листинги не обращаются к сервисам слоя v1 напрямую; весь доступ к хранилищу идёт через `v2` клиентов, которые под капотом используют `StorageClient` как single-writer и следуют storage alignment/history sync.

### 4. Conversation (Runtime session)
- Подключить редьюсер активного разговора к `LlmSession`/`ConversationOperationQueue`, обеспечив, что входящие события проходят через `AsyncStream<LlmSessionEvent>`.
- Убедиться, что промоушены сообщений выполняются в транзакциях из Phase 4, курсоры history sync двигаются только после подтверждения.
- Сохранить temp-first дисциплину: очередь отправок остаётся внутри редьюсера до подтверждённого snapshot-а, после чего `response.create` уходит пачкой согласно [обновлённому порядку](../../architecture.md#llm-inference-high-level).
- Консолидировать обработку ошибок и retry на уровне `SessionPolicy`, не изменяя UI. Если требуется fallback, он реализуется локальным адаптером внутри Conversation-фичи, без фичфлагов и только аддитивно.
- Чекпойнт: активный диалог полностью работает на `v2`, код слоя v1 присутствует только как локальный адаптер.

### 5. Inference flow (сквозной контроль)

#### Кратко для команды
- Инференс-оркестрация переехала в `ChatClient`: клиент получает доступ к `LlmSession` через `CapabilitySessionStateRegistry`, отменяет активные ответы, дожидается терминальных событий и перезапускает инференс уже с новыми `responseID`.【F:Valdis/Core/Dependencies/ChatClient.swift†L50-L283】【F:ValdisTests/v2/Chat/ChatClientTests.swift†L5-L139】
- `LlmSession` вещает события через `AsyncStream(bufferingOldest:)`, а серверные провайдеры обрабатываются очередью `ConversationOperationQueue`, которая гарантирует идемпотентность и бэкофф при повторных попытках.【F:Valdis/Core/v2/Sessions/Llm/LlmSession.swift†L92-L193】【F:Valdis/Core/v2/Conversations/ConversationOperationQueue.swift†L4-L161】【F:ValdisTests/v2/LlmSessionServerBackedQueueTests.swift†L5-L180】
- Temp-first confirmation держит очередь отправок до завершения snapshot-а: редьюсер буферизует сообщения, подтверждает temps → durable и только после этого снимает барьер на `response.create` (см. [docs/architecture.md](../../architecture.md#llm-inference-high-level) и [docs/architecture/inference.md](../../architecture/inference.md#ordering--pending-flush-guard-rails)).
- Selection хранит профиль модели и параметры инференса в `StorageClient`, синхронизирует `SelectionContext`, и при смене провайдера сбрасывает LLM-сессии через `CapabilitySessionStateRegistry`.【F:Valdis/Features/Setup/LLM/Model/LLMSelectionFeature.swift†L246-L271】【F:ValdisTests/Setup/LLMSelectionFeatureTests.swift†L100-L188】【F:Valdis/Core/Presentation/Selection/SelectionContextProvider.swift†L106-L169】【F:Valdis/Core/v2/Sessions/CapabilitySessionStateRegistry.swift†L162-L202】
- Root выполняет дисциплину `attach → hydrate → flush → subscribe`, повторяет её после ошибок и только после успешного `flush` подключает историю к `ChatShellPrototype`.【F:Valdis/Features/ChatRoot/ChatRootFeature.swift†L360-L479】【F:ValdisTests/v2/Root/RootFlushSubscribeIntegrationTests.swift†L10-L596】
- Conversation читает единый поток `LlmSessionEvent`, обновляет состояние разговоров и регистрирует терминальные события, чтобы координация отмен оставалась внутри клиента, а временная история промоутится транзакционно в Durable-слой.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L520-L616】【F:Valdis/Core/v2/History/ServerBackedHistoryProvider.swift†L226-L265】【F:ValdisTests/v2/Chat/ChatConversationFeatureTests.swift†L341-L491】

#### Как всё стыкуется
1. **Selection → StorageDependency.** Выбор модели и параметров фиксируется через `StorageSelectionWrite`, тесты подтверждают сериализацию и восстановление. `SelectionContextProvider` публикует снапшот в TCA-стор и сбрасывает сессии при смене инстанса, чтобы Root подхватил новое окружение без участия слоя v1.【F:Valdis/Features/Setup/LLM/Model/LLMSelectionFeature.swift†L246-L271】【F:ValdisTests/Setup/LLMSelectionFeatureTests.swift†L100-L188】【F:Valdis/Core/Presentation/Selection/SelectionContextProvider.swift†L106-L169】【F:Valdis/Core/Dependencies/ChatSelectionClient.swift†L44-L58】
2. **Root → LlmSession.** `SessionCoordinator` получает дескриптор и history-режим из Selection, создаёт `LlmSession` через реестр и запускает `performServerBackedLifecycle`. Интеграционные тесты фиксируют порядок `attach → hydrate → flush → subscribe` и подтверждают повторную инициализацию после сетевых ошибок или отказов очереди.【F:Valdis/Features/ChatRoot/ChatRootFeature.swift†L365-L479】【F:ValdisTests/v2/Root/RootFlushSubscribeIntegrationTests.swift†L10-L596】
3. **List/History.** `ServerBackedHistoryProvider` ведёт синк сообщений, продвигая курсор только после успешного промоушена Temp→Durable; тем самым список всегда читает согласованный `(createdAt, id)` срез без мерцаний.【F:Valdis/Core/v2/History/ServerBackedHistoryProvider.swift†L226-L265】
4. **Conversation runtime.** Reducer буферизует пользовательские сообщения, проверяет подключение, удерживает `ConversationItemsCreateEvent` в очереди до подтверждения snapshot-а и только затем отдаёт его `ChatClient`, который отменяет активный ответ и ждёт `response.cancelled | completed | failed` прежде чем запускать следующий. Регрессии подтверждены тестами на `response.cancelled` и на отправку только в активный разговор; см. также актуальное описание пайплайна в [docs/architecture.md](../../architecture.md#llm-inference-high-level).【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L520-L590】【F:Valdis/Core/Dependencies/ChatClient.swift†L129-L245】【F:ValdisTests/v2/Chat/ChatConversationFeatureTests.swift†L341-L491】【F:ValdisTests/v2/Chat/ChatClientTests.swift†L5-L139】
5. **Retries и реконнекты.** Очередь `ConversationOperationQueue` использует `SessionPolicy.RetryPolicy`, тесты покрывают стагнацию, повторные попытки и логирование. Root-интеграции демонстрируют восстановление подписки после неудачного `flush` и повторную гидратацию истории без потери событий.【F:Valdis/Core/v2/Conversations/ConversationOperationQueue.swift†L4-L161】【F:ValdisTests/v2/LlmSessionServerBackedQueueTests.swift†L5-L180】【F:ValdisTests/v2/Root/RootFlushSubscribeIntegrationTests.swift†L415-L596】
6. **Очистка наследия.** Весь инференс-цикл теперь замыкается на `ChatClient` + `SessionPolicy`; переходные TCA-фичи полностью перестали ссылаться на старые раннеры — поток подтверждён unit и интеграционными тестами нового клиента и Conversation reducer’а.【F:Valdis/Core/Dependencies/ChatClient.swift†L50-L283】【F:ValdisTests/v2/Chat/ChatClientTests.swift†L5-L139】【F:ValdisTests/v2/Chat/ChatConversationFeatureTests.swift†L452-L491】

#### Чек-лист Inference flow
- [x] Selection сериализует профиль модели и параметры инференса в `StorageClient`, тесты фиксируют восстановление и повторное использование в Root.【F:Valdis/Features/Setup/LLM/Model/LLMSelectionFeature.swift†L246-L271】【F:ValdisTests/Setup/LLMSelectionFeatureTests.swift†L100-L188】【F:Valdis/Core/Presentation/Selection/SelectionContextProvider.swift†L106-L169】
- [x] Root переинициализирует `SessionPolicy` и `LlmSession` после реконнекта, подтверждая повторный запуск `attach → hydrate → flush → subscribe` без потери событий.【F:Valdis/Features/ChatRoot/ChatRootFeature.swift†L365-L479】【F:ValdisTests/v2/Root/RootFlushSubscribeIntegrationTests.swift†L415-L596】
- [x] Conversation получает поток `AsyncStream<LlmSessionEvent>` с `bufferingOldest`, проверена дисциплина `response.cancelled → finish()` перед запуском новой генерации.【F:Valdis/Core/v2/Sessions/Llm/LlmSession.swift†L92-L193】【F:Valdis/Core/Dependencies/ChatClient.swift†L248-L283】【F:ValdisTests/v2/Chat/ChatConversationFeatureTests.swift†L452-L491】
- [x] Temp-first очередь удерживает `response.create` до завершения snapshot-а и выполняет батчевую отправку без нарушения порядка (подтверждено сценариями из [docs/architecture/inference.md](../../architecture/inference.md#ordering--pending-flush-guard-rails)).
- [x] Ретраи `SessionPolicy` при сетевых ошибках документированы тестами: повторная гидратация подтягивает Temp-записи и доводит промоушен до Durable.【F:Valdis/Core/v2/Conversations/ConversationOperationQueue.swift†L4-L161】【F:ValdisTests/v2/LlmSessionServerBackedQueueTests.swift†L5-L180】【F:ValdisTests/v2/Root/RootFlushSubscribeIntegrationTests.swift†L415-L596】
- [x] Очистка наследия завершена: инференс управляется `ChatClient`, тесты подтверждают отсутствие старой прослойки и корректные терминальные события.【F:Valdis/Core/Dependencies/ChatClient.swift†L50-L283】【F:ValdisTests/v2/Chat/ChatClientTests.swift†L5-L139】【F:ValdisTests/v2/Chat/ChatConversationFeatureTests.swift†L452-L491】

## Чек-лист готовности
- [x] Для каждой изменённой фичи (Selection, Root, List, Conversation, SetupHealthCheck) обновлены или добавлены тесты, покрывающие happy-path и негативные сценарии на новых зависимостях.
- [x] Selection-флоу использует только `v2` клиентов, переиспользуется в Settings и не тянет сервисы слоя v1.
- [x] Root-редьюсер создаёт и уничтожает сессии через `CapabilitySessionStateRegistry`, выполняя последовательность `attach → hydrate → flush → subscribe`; шаг `reconcile(up)` реализуется в Bidirectional phase.
- [x] List-фича читает историю через объединённое хранилище и держит порядок `(createdAt, id)` без дублей; `StorageClient` остаётся single-writer.
- [x] Conversation-фича потребляет `AsyncStream<LlmSessionEvent>`, выполняет промоушены и обновляет курсоры в соответствии с Phase 4/History sync; fallback реализован локальным адаптером без фичфлагов.
- [x] Инференс-поток документирован и покрыт интеграционными тестами, подтверждён порядок событий и дисциплина отмен.
- [x] Конкурентность проверена по `docs/codestyle.md`: коллбеки `@Sendable`, `AsyncStream(bufferingOldest:)`, non-`Sendable` значения не переходят через `await`, терминальные `response.cancelled` и `.error` завершают стрим одним `finish()`.
- [x] Без фичфлагов.
- [x] Inference event order соблюдён: `message.created → response.created → response.completed | response.failed | response.cancelled` (подтверждено тестами).
- [x] Non-blocking send: отправка не блокируется; новое сообщение отображается сразу, даже пока идёт отмена.
- [x] Single active response: новый `message.created` отменяет прежний инференс `CancelID.llmStream(conversationID)`; отменённый поток завершается `response.cancelled → finish()` без вторичных событий.
- [x] Storage дисциплина при отмене: временные сообщения ассистента не промоутятся; очистка темпов выполняется транзакционно.
- [x] Никогда не два стрима одновременно для одного conversation (гарантия на уровне акторов/сессии).
- [x] SelectionContext передаёт профиль модели и параметры инференса в `CapabilitySessionStateRegistry → LlmSession` без потери значений; тесты фиксируют сериализацию и восстановление.
- [x] `AsyncStream<LlmSessionEvent>` конфигурирован с `bufferingOldest` и покрыт тестами на быстрый стрим, чтобы исключить потерю токенов и рассинхронизацию порядка.
- [x] При `response.failed`/сетевых ошибках `SessionPolicy` инициирует повторный запуск инференса и повторную гидратацию без вмешательства UI; сценарий покрыт тестами на retry.
- [x] Проекции вместо кэшей: ни одна фича не хранит массивы сообщений в TCA-сторах; только `@Query` merge + DTO/VM.
- [x] DI без синглтонов: зависимости поставляются через `@Dependency`/DI, новые глобальные синглтоны не появляются.
- [x] No pre-hydrate writes: до завершения `hydrate` подтверждено тестами отсутствие мутаций стораджа.

## Что проверить тестами
- Rapid-fire: три быстрых отправки подряд дают последовательность `response.cancelled` для первых двух, активен только третий стрим; нет дублей и интерливинга токенов.
- Non-blocking UX: кнопка отправки всегда активна, новое пользовательское сообщение появляется мгновенно, даже если отмена предыдущего ещё идёт.
- Termination semantics: предыдущий стрим выдаёт ровно один терминальный `response.cancelled` и `finish()`, дальнейшие события игнорируются; `.error` также единичен и закрывается `finish()`.
- Promotion/cursor: при отмене ассистента сообщения не промоутятся, курсор истории продвигается только по подтверждённым сервером событиям.
- Sendable/CancelID дисциплина: все колбэки помечены `@Sendable`, используется `AsyncStream(bufferingOldest: ...)`, повторное использование `CancelID.llmStream` гасит предыдущий поток без утечек.
- Loopback guard: при `baseURL` вида `loopback` Selection переключается на `.local`, тест подтверждает, что серверный режим не активируется.

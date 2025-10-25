# Phase 5 — Feature migration (Selection → Root → List → Conversation)

## Контекст и уровень работ
- Фаза 5 продолжает миграцию на стек `v2`, описанный в `docs/session-migration-plan.md`, но остаётся внутри существующих TCA-фич без изменения SwiftUI-компонентов. Меняем зависимости, маршрутизацию событий, сторедж и структуру `ViewState`, сохраняя верстку и тексты.
- Работаем на уровне редьюсеров, клиентов и `Dependencies`. `ViewState` можно и нужно расширять для подгрузки данных и состояния, но любые обновления подаются через существующие сторы; сами SwiftUI-компоненты и тексты не меняем.
- Основной ориентир по артефактам и контрактам — `docs/tasks/v2-phase4.md`; Phase 5 опирается на уже реализованные storage alignment и history sync.

## Цель фазы
- Поэтапно переключить пользовательский поток (Selection → Root → List → Conversation) на новую сессию и сторедж без отката к предыдущим шагам. Каждая подсекция завершает свой онбординг прежде чем стартует следующая, что уменьшает бэктрекинг.
- Поддержать единый inference-flow: подготовка запроса, запуск `LlmSession`, приём событий, промоушен в сторедж и обновление состояния UI.

## Подфазы

> Тестирование обязательно для всех фич, которые меняются или создаются в рамках фазы: Selection (включая Onboarding/Settings/SetupHealthCheck), Root, List, Conversation. Каждый этап сопровождаем добавлением или обновлением модульных/интеграционных тестов, фиксирующих новые зависимости и сценарии happy-path/ошибок согласно `docs/tests.md`.

### 1. Selection (Onboarding / Settings / SetupHealthCheck)
- Перенастроить Selection-флоу на `v2` клиентов (`ChatSelectionClient`, `ModelProvisioningRouter`) и переиспользовать его в трёх местах: экран Onboarding, окно Settings и SetupHealthCheck. Логика одна, отличия только в UI-обёртке.
- Запросы списка моделей идут только через `ModelProvisioningRouter`, прогресс и загрузки отображаются по `ProvisionEvent`/`InstallableResource`; `ServerBackedHistoryProvider` не участвует в выборе модели и фиксирует лишь источник истории.
- В `SelectionBootstrapper` сначала проставить дефолты для LLM (профиль модели, параметры инференса), затем вызвать `ensureHistorySelection()` и применить правило: `history = (providerKind == .serverBacked && connectionType == .remote && !isLoopback(baseURL)) ? .serverBacked : .local`. Гард исключает loopback из серверного режима и покрывается тестом, Selection во всех точках входа стартует с согласованными настройками без ручного вмешательства.
- При смене LLM или history провайдера SelectionContext сбрасывает `sync/state.json` и инициирует повторную синхронизацию списка и активного разговора; при серверном провайдере история автоматически повторно синхронизируется при переподключении и после активации приложения.【F:Valdis/Core/Runtime/SelectionChangeMonitor.swift†L9-L155】【F:Valdis/Core/Presentation/SelectionContextProvider.swift†L20-L197】
- Закрыть все legacy-зависимости (`RealtimeProviderListService` и т.п.), оставив лишь адаптеры, которые работают поверх `v2`.

#### 1.1 Onboarding (InitialSetup + CapabilitySetupView)
- Обновить `CapabilitySetupFeature` и вложенные step views так, чтобы они брали данные и прогресс только из `ModelProvisioningRouter`, публикуя единый `SelectionContext` для последующего переиспользования в Settings.
- Перенести валидации и переходы между шагами на `SelectionContext` и новые provisioning события, убедившись, что completion `InitialSetupFeature` возвращает целостный снапшот выбора.

#### 1.2 Settings (SetupTabsView)
- Подключить `SetupTabsView` и связанные редьюсеры к тому же `SelectionContext`, что и онбординг, исключив дублирование логики и сохранив различия только в обёртках SwiftUI.
- Проверить работу на macOS/iOS, чтобы табы корректно получают provisioning прогресс и статус history guard без отдельных сторы.

#### 1.3 SetupHealthCheck
- Переписать `SetupHealthWorkflowRunner` на `ModelProvisioningRouter` и новые selection клиенты, обеспечив, что health check читает те же снапшоты, что и основное приложение.
- В тестах зафиксировать последовательность `ProvisionEvent` и корректную синхронизацию с bootstrapper'ом без обращения к legacy `SessionFactory`.

- Чекпойнт: Selection повторно используется в Settings без форков логики; выбор модели и прогрессы в онбординге/настройках/health check опираются только на `v2` клиентов. История синхронизируется позже (Root/List), поэтому Selection не читает и не пишет курсоры.

### 2. Root (Session bootstrapping)
- Подключить `RootFeature` к `SessionRegistry` (`docs/session-migration-plan.md`, Phase 3), гарантируя, что создание и уничтожение корневой сессии проходит через `v2` фабрики.
- Перенести запуск гидратации/подписок на строгую последовательность `attach → hydrate → flush → subscribe`, не трогая UI. Root отвечает за корректную настройку `HistorySyncStateClient` и покрывается тестами, которые проверяют использование `CancelID.history`.
- Вставка шага `reconcile(up)` между `hydrate` и `flush`, поднимающая локальные `create/edit/delete`, перенесена в Phase 6 (см. `docs/tasks/v2-phase6.md`). Phase 5 ограничивается подтверждением последовательности `attach → hydrate → flush → subscribe` и повторным использованием `CancelID.history`.
- Чекпойнт: Root-редьюсер инициирует attach/hydrate/flush/subscribe без обращения к legacy сервисам; отмена Root-скоупа завершает `SessionRegistry` подписки.

### 3. List (History surface)
- Обновить редьюсер списка разговоров так, чтобы чтение шло через объединённые выборки `Temp + Durable`, подготовленные Phase 4. Вью продолжает читать `ViewState`, поэтому изменения ограничиваются хранилищем и зависимостями.
- Провести миграцию клиентов списка (`ConversationsClient`, `ChatWorkflowClient`) на `v2` storage APIs, сохраняя порядок `(createdAt, id)` и фильтрацию дублей по `(updatedAt, id)`.
- Чекпойнт: листинги не обращаются к legacy-сервисам напрямую; весь доступ к хранилищу идёт через `v2` клиентов, которые под капотом используют `WorkflowStorageClient` как single-writer и следуют storage alignment/history sync.

### 4. Conversation (Runtime session)
- Подключить редьюсер активного разговора к `LlmSession`/`ConversationOperationQueue`, обеспечив, что входящие события проходят через `AsyncStream<LlmSessionEvent>`.
- Убедиться, что промоушены сообщений выполняются в транзакциях из Phase 4, курсоры history sync двигаются только после подтверждения.
- Консолидировать обработку ошибок и retry на уровне `SessionPolicy`, не изменяя UI. Если требуется fallback, он реализуется локальным адаптером внутри Conversation-фичи, без фичфлагов и только аддитивно.
- Чекпойнт: активный диалог полностью работает на `v2`, legacy-слой присутствует только как локальный адаптер.

### Подфаза: Inference flow (сквозной контроль)
- Задокументировать и реализовать единый поток инференса, охватывающий все подсекции: формирование запроса (Selection), запуск сессии и гидратация (Root), отображение истории (List), приём/промоушен событий (Conversation).
- Фиксируем дисциплину событий: `message.created → response.created → response.completed | response.failed | response.cancelled`. Новый `message.created` для Conversation немедленно отменяет текущий инференс через `CancelID.llmStream(conversationID)` и запускает новый поток после подтверждённой отмены.
- Прописать гарантии по конкурентности: все коллбеки `@Sendable`, `AsyncStream` создаётся с `bufferingOldest`, не передавать non-`Sendable` через `await`, терминальные `response.cancelled` и `.error` завершают стрим ровно одним `finish()`.

## Чек-лист готовности
- [ ] Для каждой изменённой фичи (Selection, Root, List, Conversation, SetupHealthCheck) обновлены или добавлены тесты, покрывающие happy-path и негативные сценарии на новых зависимостях.
- [x] Selection-флоу использует только `v2` клиентов, переиспользуется в Settings и не тянет legacy сервисы.
- [ ] Root-редьюсер создаёт и уничтожает сессии через `SessionRegistry`, выполняя последовательность `attach → hydrate → flush → subscribe`; шаг `reconcile(up)` реализуется в Phase 6.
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
- [ ] Проекции вместо кэшей: ни одна фича не хранит массивы сообщений в TCA-сторах; только `@Query` merge + DTO/VM.
- [ ] DI без синглтонов: зависимости поставляются через `@Dependency`/DI, новые глобальные синглтоны не появляются.
- [ ] No pre-hydrate writes: до завершения `hydrate` подтверждено тестами отсутствие мутаций стораджа.

## Что проверить тестами
- Rapid-fire: три быстрых отправки подряд дают последовательность `response.cancelled` для первых двух, активен только третий стрим; нет дублей и интерливинга токенов.
- Non-blocking UX: кнопка отправки всегда активна, новое пользовательское сообщение появляется мгновенно, даже если отмена предыдущего ещё идёт.
- Termination semantics: предыдущий стрим выдаёт ровно один терминальный `response.cancelled` и `finish()`, дальнейшие события игнорируются; `.error` также единичен и закрывается `finish()`.
- Promotion/cursor: при отмене ассистента сообщения не промоутятся, курсор истории продвигается только по подтверждённым сервером событиям.
- Sendable/CancelID дисциплина: все колбэки помечены `@Sendable`, используется `AsyncStream(bufferingOldest: ...)`, повторное использование `CancelID.llmStream` гасит предыдущий поток без утечек.
- Loopback guard: при `baseURL` вида `loopback` Selection переключается на `.local`, тест подтверждает, что серверный режим не активируется.

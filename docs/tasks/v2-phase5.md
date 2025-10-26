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

### 5. Inference flow (сквозной контроль)
- Убираем прослойку `InferenceWorkflowManager`: orchestration живёт внутри `SessionPolicy` и `ChatWorkflowClient`, которые формируют единый сценарий из Selection → Root → List → Conversation.
- **Подготовка (Selection).** Пользовательский ввод собирается в `SelectionContext`, который фиксирует профиль модели и параметры инференса. Контекст сериализуется в `WorkflowStorageClient` (временное хранилище) и публикуется в `SessionRegistry` без участия legacy-сервисов.
- **Запуск (Root).** После `attach` `SessionRegistry` порождает `LlmSession` и обогащает его снапшотом Selection. Root инициирует `hydrate → flush → subscribe`, создавая `AsyncStream<LlmSessionEvent>` с `bufferingOldest`. При реконнекте (например, WebSocket) `SessionPolicy` повторяет `attach` и `hydrate`, сохраняя курсоры.
- **История (List).** `WorkflowStorageClient` записывает события `message.created` и `response.*` в Temp-таблицы. После подтверждения `response.completed` или `response.failed` данные транзакционно промоутятся в Durable-слой, List читает агрегированный срез `(createdAt, id)`.
- **Рантайм (Conversation).** Conversation подписывается на `AsyncStream<LlmSessionEvent>`. Поток событий строго упорядочен: `message.created → response.created → response.completed | response.failed | response.cancelled`. Новый `message.created` инициирует отмену через `ChatWorkflowClient`, который сам формирует `CancelID.llmStream(conversationID)` и не раскрывает идентификатор наружу; UI/редьюсер работает только с действием «отмена текущего стрима» и ожидает терминальный `response.cancelled → finish()` перед запуском новой генерации. Редьюсер может принимать несколько пользовательских сообщений подряд: каждое новое отправление сначала просит отмену текущего стрима, дожидается подтверждённого `response.cancelled → finish()` и лишь затем запускает новую генерацию, поэтому пользователь не видит блокировок и получает гарантированный порядок ответов.
- **Ретраи и реконнекты.** При обрыве соединения Root инициирует повторную подписку; Conversation получает `response.cancelled` и повторяет дозапрос истории через `HistorySyncStateClient`. Если промоушен в Durable не успел завершиться, повторная гидратация подтянет Temp-записи и доведёт их до финального состояния.
- **Конкурентность и конфликты.** Все коллбеки помечены `@Sendable`, данные в акторах копируются в локальные `let` перед `await`. Конкурирующие `message.created` для одного разговора сериализуются `ConversationOperationQueue`: только одна активная генерация, остальные ожидают отмены предыдущей. Повторный дозапрос истории использует тот же `CancelID.history`, предотвращая гонки между Root и Conversation.
- **Очистка наследия.** После закрепления потока удаляем неиспользуемые сущности (`InferenceWorkflowManager`, прокладки legacy-клиентов, старые cancel IDs), фиксируя это отдельной задачей внутри этой подфазы, чтобы долгов не осталось к старту Phase 6.
- **Порог по объёму.** Если объём изменений внутри Conversation/SessionPolicy превысит 2–3 итерации ревью или потребует значимого переписывания storage-адаптеров, выносим переполнение в дополнительный подпункт Phase 5 (например, «5.1 Runtime hardening»). При необходимости масштабной доработки storage/гидратации переносим её в Phase 6, чтобы не смешивать задачи.

#### Чек-лист Inference flow
- [ ] Selection сериализует профиль модели и параметры инференса в `WorkflowStorageClient`, тесты фиксируют восстановление и повторное использование в Root.
- [ ] Root переинициализирует `SessionPolicy` и `LlmSession` после реконнекта, подтверждая повторный запуск `attach → hydrate → flush → subscribe` без потери событий.
- [ ] Conversation получает поток `AsyncStream<LlmSessionEvent>` с `bufferingOldest`, проверена дисциплина `response.cancelled → finish()` перед запуском новой генерации.
- [ ] Ретраи `SessionPolicy` при сетевых ошибках документированы тестами: повторная гидратация подтягивает Temp-записи и доводит промоушен до Durable.
- [ ] Очистка наследия завершена: `InferenceWorkflowManager` и legacy cancel IDs удалены после внедрения нового потока.

## Чек-лист готовности
- [x] Для каждой изменённой фичи (Selection, Root, List, Conversation, SetupHealthCheck) обновлены или добавлены тесты, покрывающие happy-path и негативные сценарии на новых зависимостях.
- [x] Selection-флоу использует только `v2` клиентов, переиспользуется в Settings и не тянет legacy сервисы.
- [x] Root-редьюсер создаёт и уничтожает сессии через `SessionRegistry`, выполняя последовательность `attach → hydrate → flush → subscribe`; шаг `reconcile(up)` реализуется в Phase 6.
- [x] List-фича читает историю через объединённое хранилище и держит порядок `(createdAt, id)` без дублей; `WorkflowStorageClient` остаётся single-writer.
- [x] Conversation-фича потребляет `AsyncStream<LlmSessionEvent>`, выполняет промоушены и обновляет курсоры в соответствии с Phase 4/History sync; fallback реализован локальным адаптером без фичфлагов.
- [x] Инференс-поток документирован и покрыт интеграционными тестами, подтверждён порядок событий и дисциплина отмен.
- [x] Конкурентность проверена по `docs/codestyle.md`: коллбеки `@Sendable`, `AsyncStream(bufferingOldest:)`, non-`Sendable` значения не переходят через `await`, терминальные `response.cancelled` и `.error` завершают стрим одним `finish()`.
- [x] Без фичфлагов.
- [x] Inference event order соблюдён: `message.created → response.created → response.completed | response.failed | response.cancelled` (подтверждено тестами).
- [x] Non-blocking send: отправка не блокируется; новое сообщение отображается сразу, даже пока идёт отмена.
- [x] Single active response: новый `message.created` отменяет прежний инференс `CancelID.llmStream(conversationID)`; отменённый поток завершается `response.cancelled → finish()` без вторичных событий.
- [x] Storage дисциплина при отмене: временные сообщения ассистента не промоутятся; очистка темпов выполняется транзакционно.
- [x] Никогда не два стрима одновременно для одного conversation (гарантия на уровне акторов/сессии).
- [x] SelectionContext передаёт профиль модели и параметры инференса в `SessionRegistry → LlmSession` без потери значений; тесты фиксируют сериализацию и восстановление.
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

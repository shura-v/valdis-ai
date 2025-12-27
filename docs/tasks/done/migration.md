# Descriptor-free session pipeline migration

> TODO checklist: отмечаем каждый завершённый пункт галочкой прямо в этом документе.
> Каждое завершённое изменение сопровождаем записью в `changelog.md`.

## Target state
- [x] `ProviderDescriptor` создаётся и управляется только selection/registry. *(Тип удалён; selection работает со снапшотами.)*
- [x] `CapabilitySessionRegistry` публикует изменение активных провайдеров, хранит метаданные режима и реализует `beforeDisconnect` хук. *(События/потоки см. `Valdis/Core/v2/Sessions/CapabilitySessionRegistry.swift:321-479`, `CapabilitySessionStateRegistry` hooks в `Valdis/Core/v2/Sessions/CapabilitySessionStateRegistry.swift:1-140`, тесты `ValdisTests/v2/CapabilitySessionRegistryTests.swift` и `ValdisTests/v2/History/HistoryPipelineTests.swift` подтверждают `beforeDisconnect`/mode публикации.)*
- [x] Фичи и клиенты работают через `CapabilitySessionRegistry`/session API, не конструируют `ProviderDescriptor`, используют свойства сессии (например, `mode`, `requiresConnection`).
- [x] Setup-UI обновляет selection и читает состояние из registry; временные `SessionsClient` проверки отсутствуют.
- [x] Один конвейер запуска сессий, без параллельных реализаций после миграции. *(Легаси `SessionsClient`/`LegacySessionRegistry` удалены; единый путь `CapabilitySessionRegistry` → `CapabilitySessionsClient` обслуживает UI, realtime и setup — см. `Valdis/ValdisApp.swift:157-230`, `Valdis/Core/v2/Dependencies/CapabilitySessionsClient.swift`, `Valdis/Core/v2/Dependencies/InferenceSessionsClient.swift`.)*
- [x] UI не передаёт `ProviderDescriptor` в инфраструктурные клиенты ни при каких условиях.

## Guiding principles
1. Параллельная реализация допускается только на время миграции и держится за счёт временных адаптеров/инъекций (без feature-флагов).
2. Все события смены selection/эвикшены/ручные перезапуски проходят через единый `beforeDisconnect` в registry.
3. Никаких `ensure*`/`recreate*` API в публичных сервисах: lifecycle целиком в registry/ConnectionEntry, наружу торчат только события и снапшоты.
4. После завершения работ старый pipeline удаляется целиком.
5. Новый pipeline не использует `ProviderDescriptor`; убедиться, что он остаётся только в легаси-адаптерах на время перехода. ✅ Завершено.

## Rollout plan

### Stage A – Инфраструктурная подготовка
- [x] Добавить в `CapabilitySessionRegistry` публичные уведомления:
  - [x] событие «активный descriptor по capability изменился» (даже если descriptor — временный API);
  - [x] `beforeDisconnect` hook, вызываемый перед клиентским teardown (reset, смена selection, idle eviction).
- [x] Ввести `ConnectionEntry` в registry (по capability, под активным `currentConnectionId`): статус (`connecting/connected/failed`), `revision`, атомарные переключения `currentConnectionId` без промежуточного `idle`, публикация `SessionStateChanged` после заполнения метаданных.
- [x] Добавить `SessionState` поток (новый `CapabilitySessionStateRegistry` в акторе) и хранить lifecycle через `ConnectionEntry`; события `CapabilitySessionEvent` доступны клиентам.
- [x] Перевести registry и клиентов на единый `ProviderSnapshot` (без промежуточных DTO) и убедиться, что `ProviderDescriptor` остаётся только в легаси адаптерах.
- [x] Зафиксировать требования к мостам в legacy (`ChatClient`, keep-alive): при любом релизе они вызывают `CapabilitySessionsClient.reset` для capability, чтобы не оставлять фоновые сессии.
- [x] Пометить легаси API (`ProviderDescriptor`, `CapabilitySessionStateRegistry`, `llm/stt/ttsSession`, `existing*`, `ensureSession`) как deprecated.
- [x] Обновить `ChatClient`, `SessionKeepAliveManager`, history/runtime сервисы, чтобы они слушали эти уведомления, сохранив существующие ручные вызовы до завершения миграции (временный guard вместо фича-флага).
- [x] Пометить `CapabilitySessionRegistry`/`CapabilitySessionRegistryClient` как deprecated; дальнейшие этапы миграции используют потоки `CapabilitySessionStateRegistry` и capability-специфические адаптеры без этого фасада.

- [x] Зафиксировать карту слоёв и критерии «готово», согласовать адаптеры на время миграции:
  - **History** – `Core/v2/ChatShell`, `HistoryProviderFactory`, `HistorySyncRequestDispatcher`, связанные SwiftUI. ✅ Перенесли orchestration в `HistoryPipeline`, всё работает на snapshots/SessionState.
  - **Setup** – `Valdis/Features/Setup/**`, `SetupHealthRunner`, `SelectionContextProvider`, `SelectionBootstrapper`, `AppSettings`, клиенты `SessionsClient`, selection/storage. Особенность: много прямых `ProviderDescriptor`; переводим первым, вводим snapshots/SessionState, legacy (`SessionsClient`, health) оставляем через адаптеры. После завершения подготавливаем lint/ревью-правила, но не включаем до финала слоя.
  - **Inference** – `Core/v2/Conversations/LocalMessageFacet`, `Core/v2/Inference/InferenceRunner`, `Core/Dependencies/ChatClient`, `ServerBackedMessageFacet`, `ServerRuntime/RealtimeRoutes`, realtime bridges, TCA эффекты отправки. После Setup переводим на `ProviderSnapshot`/SessionState`; временные адаптеры под legacy путь отключены.
  - **Capability selection pipeline** – цель: убрать зависимость `CapabilitySessionRegistry.updateSelection` от SwiftUI сцены. После переноса history reducers на SessionState: вытащить `SelectionContext` из SwiftUI-провайдера в актор/service, запускать `updateSelection` без `SelectionWindowLifecycle`, а UI оставить наблюдателем. Учесть health-checkи и legacy keep-alive при замене.
- **Chat & KeepAlive** – `Features/ChatRoot`, `Features/ChatConversation`, `Features/ChatRoot/RealtimeObserverFeature.swift`, `Core/v2/History/HistoryPipeline.swift`, `Features/ChatRoot/ChatRootFeature.SessionKeepAliveFeature`, `SessionKeepAliveClient`, чатовые координации, keep-alive. Заключительный этап: reducers и клиенты используют snapshot/SessionState, legacy пути закрыты; после этого Stage G снимает адаптеры и удаляет `ProviderDescriptor` из фич.

### Stage B – History слой *(должен быть завершён до старта Stage C/D)*
- [x] Завершить оставшиеся работы по истории из `docs/tasks/done/history-replay-after-disconnect.md`, сохранив достигнутый пайплайн (Phase 1–5 см. `docs/tasks/done/history-migration.md`).
- [x] Развернуть `HistoryPipeline` (актор/сервис), который подписывается на `CapabilitySessionsClient.observe(.history)`, управляет before-disconnect hook'ами и отдаёт команды в чатовый слой (см. `Core/v2/History/HistoryPipeline.swift`).
- [x] Перенести историю из `ChatRootFeature` и selection-провайдера в этот актор; убрать `HistorySessionObserverFeature`, оставив только прямую маршрутизацию сигналов через HistoryPipeline. Удалить оставшиеся зависимости от SwiftUI lifecycle.
- [x] Зафиксировать архитектурную границу: HistoryPipeline отвечает только за durable sync/replay и статус, а запуск `response.create`, инференс и будущие STT/TTS действия остаются в Messaging слое (`ServerBackedMessageFacet`/`LocalMessageFacet`). Это позволит избежать превращения history-пайплайна в «god object» при расширении каналов.
- [x] Обновить тесты и документацию (архитектура, changelog) по новому history-пайплайну.
- [x] Реализовать разделение durable history и командного канала по плану `docs/tasks/done/history-durable-sync.md`.

### Stage C – Setup слой (анализ → план → реализация)
- [x] **Stage C завершён:** setup UI/health/selection работают только через snapshots/`SessionState`, legacy доступ остаётся внутри временных адаптеров (см. раздел C3).

#### C1 – Анализ setup слоя
- [x] Проинвентаризировать все обращения Setup-редьюсеров и UI к `ProviderDescriptor`, `SessionsClient`, `LegacySessionRegistry` (`Valdis/Features/Setup/**`, `SetupHealthRunner`).
- [x] Подтвердить текущие точки входа selection → capability sessions (`SelectionContextProvider`, `SelectionWindowLifecycle`) и зависимости health checks от активных сессий.

#### C2 – План setup слоя
- [x] Согласовать целевые адаптеры (`SetupSessionsClient`, расширение `SelectionContext`, обновлённый `SetupDisplayContext`) и задокументировать их обязанности.
- [x] Зафиксировать критерии готовности слоя и структуру чеклиста реализации (раздел B3) вместе с требованиями к changelog.

#### C3 – Инфраструктура и история *(завершено)*

- **Инфраструктура и адаптеры**
- [x] **Infrastructure task:** допилить `CapabilitySessionStateRegistry` по спецификации (`docs/tasks/client-and-disconnects.md`).
- [x] **Infrastructure task:** реализовать `CapabilitySessionsClient` по спецификации (`docs/tasks/client-and-disconnects.md`), включив `current/observe`, `with*Session`, регистрационные хуки и запрещая дополнительные клиентов.
- [x] Ввести единый `CapabilitySessionsClient`, работающий поверх `CapabilitySessionStateRegistry`, с API:
  - `observe(_:)` / `current(_:)` — чтение и подписка на `SessionState` по capability;
  - `withLlmSession` / `withSttSession` / `withTtsSession` — доступ к уже поднятой сессии без `ProviderDescriptor`, используя актуальный `ConnectionEntry`.
  - `addBeforeDisconnectHook` / `removeBeforeDisconnectHook` — awaitable хуки, привязанные к `(capability, connectionId)`; registry ждёт их завершения только для контролируемых disconnect'ов и не блокируется на внешних сбоях.
- [x] Подключить новый клиент в `SelectionContextProvider`: использовать `observe` для стримов, `current` для onAppear, при этом не хранить `SessionState` внутри selection-слоя и не вводить вспомогательные сторы.
- [x] **History capability branch:** работы вынесены в `docs/tasks/done/history-replay-after-disconnect.md`.

-**Миграция редьюсеров и UI**

#### C4 – Setup via selection only *(старт после завершения Stage B)*
**НЕ РАСШИРЯЕМ ЛЕГАСИ.** Любые предложения по совместимости или правкам в старом пути обязательно предварительно согласуем.
- [x] Зафиксировать инвентаризацию текущих обращений к `ProviderDescriptor`, `SessionsClient`, `LegacySessionRegistry` в setup-редьюсерах/вью/health; задокументировать выводы прямо в этой секции перед стартом реализации.
  - **Reducers:** `LLMSelectionFeature`, `TTSSelectionFeature`, `WhisperSelectionFeature` хранят `ProviderDescriptor` в состоянии и вызывают `sessions.resolve*`/`ProviderDescriptor.kind` при листинге моделей и валидации (см. `Valdis/Features/Setup/LLM/Model/LLMSelectionFeature.swift`, `Valdis/Features/Setup/Steps/TTS/TTSSelectionFeature.swift`, `Valdis/Features/Setup/Steps/STT/Whisper/WhisperSelectionFeature.swift`). Провайдерские редьюсеры (`Capability/Providers/OllamaSetupFeature.swift`, `ServerBackedSetupFeature.swift`) вручную собирают/модифицируют `ProviderDescriptor` перед вызовами `sessions.resolve*` и storage.
  - **Views & components:** SwiftUI-слои (`OllamaModelSetupView`, `OllamaSetupView`, `ServerBackedSetupView`, `WhisperSetupView`, `AppleTTSSetupView`) ранее создавали `ProviderDescriptor` через выделенный инициализатор `init(snapshot:)` перед передачей в редьюсеры, тем самым дублируя конвертацию снапшотов.
  - **Health & diagnostics:** `SetupHealthRunner` одновременно использует `CapabilitySessionRegistryClient` и legacy `SessionsClient`, строит `ProviderDescriptor` для health-checkов и напрямую вызывает `resolveLLM`/`resolveSTT`/`resolveTTS` (см. `Valdis/Features/Setup/Health/SetupHealthRunner.swift`).
  - **Selection bootstrap/helpers:** вспомогательные контексты (`SelectionContextProvider`, `SetupDisplayContext`) ещё не имеют выделенного клиента; провайдерские id/descriptor попадают в setup состояния напрямую из selection снапшотов.
- [x] Спроектировать `SetupSessionsClient` как тонкую обёртку над `CapabilitySessionsClient` (API: `observe/current`, `with*Session`, подготовленные команды `runListModels/runListVoices/runDownload`); оформить контракт в новой заметке `docs/tasks/setup-sessions-client.md` и сослаться на неё в changelog.
  - Реализация: `Valdis/Core/Dependencies/SetupSessionsClient.swift`, покрытие `ValdisTests/Setup/SetupSessionsClientTests.swift`.
- [x] Встроить `SetupSessionsClient` в selection-слой (`SetupDisplayContext`, `SelectionContextProvider`), чтобы снапшоты и `SessionState` приходили из одного источника; отказаться от хранения сессий внутри selection.
- [x] Последовательно мигрировать capability-редьюсеры (LLM → STT → TTS → History) на снапшоты и `SessionState`, заменив все обращения к `ProviderDescriptor`/legacy API на вызовы `SetupSessionsClient`; для каждого блока обновить существующие тесты.
- [x] Обновить SwiftUI-вью и вспомогательные сторы (`*SetupView`, компоненты) так, чтобы они оперировали снапшотами и состоянием сессий, без `ProviderDescriptor.init(snapshot:)` и временных DTO.
- [x] Переписать health overlay на `SetupSessionsClient` + `SessionState`: удалить `SetupHealthRunner`, отрисовывать статусы напрямую из фаз сессий (LLM/STT/TTS).
- [x] Расширить тестовое покрытие: добавить интеграционные сценарии смены провайдера/ошибок подключения, скорректировать UI snapshot/feature-тесты (базовые reducer-тесты `SetupHealthCheckFeatureTests` уже есть). *(Добавлены `OllamaSetupFeatureTests` и `ServerBackedSetupFeatureTests`, покрывающие успех/ошибки и смену провайдера через `SetupSessionsClient.observe`.)*
- [x] Обновить `docs/changelog.md` и гайды по setup, отразив новый поток данных, перечислив оставшиеся временные адаптеры и сроки их удаления.

### Stage D – Inference слой
- [x] **Stage D завершён:** локальный и server-backed inference (включая realtime маршруты и `ChatClient`) работают поверх `CapabilitySessionsClient`/`InferenceSessionsClient`, не создают `ProviderDescriptor`; `LegacySessionRegistry` удалён.

#### D1 – Анализ inference слоя
- [x] Проинвентаризировать локальный inference (`Valdis/Core/Dependencies/LocalMessageFacetClient.swift`, `Valdis/Core/v2/Conversations/Facets/LocalMessageFacet.swift`, `Valdis/Core/v2/Inference/InferenceRunner.swift`):
  - `LocalMessageRequest` и `InferenceRequest` хранят `ProviderDescriptor`; дескриптор создаётся в UI (`Valdis/Features/ChatConversation/ChatConversationFeature.swift:764`, `Valdis/ServerRuntime/RealtimeRoutes.swift:128`) перед передачей в локальный поток.
  - `LocalMessageFacet` передавал дескриптор в `LocalMessageRequest` и инициировал `InferenceRunner.run`, не видел `SessionState`; отмены выполнялись через `ConversationRuntimeStore.cancel` и ручные вызовы `applyErrorState`. *(Устранено: фасет работает с `SessionState` и lease.)*
  - `InferenceRunner` строил `SessionKey` и использовал `LegacySessionRegistry.acquire`/`release` для работы с `LlmSession`; события обрабатывались напрямую из `LlmSession.events`, а отмены опирались на `registry.release` и `runtimeStore`. *(Устранено: теперь используется `InferenceSessionsClient.withSession`.)*
  - Не было привязки к `CapabilitySessionsClient` или `beforeDisconnect` hook'ам; `LegacySessionRegistry.reset` был единственным способом очистки. *(Устранено: cleanup проходит через before-disconnect хуки клиента.)*
- [x] Проанализировать server-backed пайплайн (`Valdis/Core/Dependencies/ServerBackedMessageFacetClient.swift`, `Valdis/Core/v2/Conversations/Facets/ServerBackedMessageFacet.swift`, `Valdis/Core/Dependencies/ChatClient.swift`):
  - `ServerBackedMessageFacet` требовал `ProviderDescriptor` для stage/submit, прокидывал его в `ChatClient` и temp history. *(Устранено: работает с `ProviderSnapshot`/`SessionState`.)*
  - `ChatClient` хранил `conversationDescriptors`, строил `SessionKey`, использовал `LegacySessionRegistry.acquire/withSession` и вручную управлял жизненным циклом через `registry.release` и собственный учёт activeResponses. *(Устранено: теперь только `withLlmSession`/lease.)*
  - Поведение по `requiresConnection` вычислялось из `descriptor.connectionType`, без зависимости от `SessionState`; cancel и retry реализовывались поверх `LegacySessionRegistry` и `LlmSession`. *(Устранено: логика читает `SessionState.requiresConnection` и использует lease.)*
- [x] Задокументировать realtime- и UI-маршрутизацию (`Valdis/ServerRuntime/RealtimeRoutes.swift`, `Valdis/Features/ChatConversation/ChatConversationFeature.swift`, `docs/architecture/inference.md`):
  - Реалтайм хендлеры используют `CapabilitySessionsClient` лизы для probe/list, а `LocalMessageFacet` запускает локальный inference напрямую через `InferenceSessionsClient`.
  - UI (`ChatConversationFeature.flushEffect`) опирается на `SessionState` и `CapabilitySessionsClient` для выбора локального/серверного пути, избегая `ProviderDescriptor`.
  - Health/diagnostics потребляют `SetupSessionsClient`; легаси `SessionsClient` удалён.
- [x] Обновить матрицу тестов (`ValdisTests/v2/Conversations/LocalMessageFacetTests.swift`, `ValdisTests/v2/Chat/ChatClientTests.swift`, `ValdisTests/RealtimeRoutesTests.swift`):
  - Покрытие есть для happy-path локального inference, отмены и ошибок `LocalMessageFacet`/`InferenceRunner`, а также для `ChatClient` submit/cancel и realtime ingress.
  - Пробелы: нет тестов на before-disconnect отработку, отсутствуют проверки интеграции `SessionState`/`CapabilitySessionsClient`, не моделируются reconnect сценарии для realtime и server-backed очереди.
#### D2 – План inference слоя
- [x] Согласовать и задокументировать целевой контракт inference-пайплайна на `ProviderSnapshot`/`SessionState` — подготовлен черновик `docs/tasks/inference-pipeline.md` (разделы «Target contract» и «Session lifecycle»).
- [x] Определить стратегию поэтапного удаления `ProviderDescriptor` из inference-слоя — см. `docs/tasks/inference-pipeline.md` раздел «ProviderDescriptor removal».
- [x] Описать этапы включения (локальные запросы → server-backed → realtime) и критерии валидации/отката — см. раздел «Rollout plan» в `docs/tasks/inference-pipeline.md`.
#### D3 – Инфраструктура и зависимости
- **Новые клиенты**
- [x] Реализовать `InferenceSessionsClient` поверх `CapabilitySessionsClient` (`Valdis/Core/v2/Dependencies/InferenceSessionsClient.swift`): `current/observe`, `withActiveSession`, `runInference`, `cancel`, `events`, `addBeforeDisconnectHook`; API работает с `ProviderSnapshot`/`SessionState`.
- [x] Удалить `ProviderDescriptor` из инфраструктурных моделей/клиентов inference-слоя (новые типы запросов, структуры команд) и заменить на `ProviderSnapshot`/поля из `SessionState`.
- **Dependency wiring**
- [x] Обновить `Valdis/ValdisApp.swift` и `DependencyValues` так, чтобы `LocalMessageFacet`, `InferenceRunner`, `ServerBackedMessageFacet`, `ChatClient` получали `InferenceSessionsClient`/`CapabilitySessionsClient`.
- [x] Перевести `RealtimeDependencies`/`RealtimeContext` на новые зависимости; интерфейс `RealtimeRoutes` можно упростить/поменять, если итоговый контракт станет чище.
- **SessionState**
- [x] Удалить поле `revision` из `SessionState` и всех зависимостей, обновив генерацию state и тесты.\

#### D4 – Локальный inference
- **Контракты**
- [x] Заменить поле `descriptor` на `ProviderSnapshot`/`SessionState` в `LocalMessageRequest` и `InferenceRequest`; обновить все вызовы (`Valdis/Features/ChatConversation/ChatConversationFeature.swift`, `Valdis/ServerRuntime/RealtimeRoutes.swift`, тесты) и убрать `ProviderDescriptor.init(snapshot:)`.
- [x] Расширить `ConversationRuntimeStore`/`LocalMessageFacet` метаданными `connectionId`, чтобы `beforeDisconnect` мог отменять активные задания (в Stage D5 эта связка упразднена — см. `docs/architecture/inference.md`).
- **Реализация**
- [x] Переписать `LocalMessageFacet` на `InferenceSessionsClient`: запуск `submit/startResponse` использует `SessionState`, регистрирует `beforeDisconnect` hook, очищает `ConversationRuntimeStore` при disconnect, не держит дубликаты состояния.
- [x] Ввести атомарный lease API для LLM: `InferenceSessionsClient.withActiveSession` закрепляет текущую сессию и возвращает снапшот + guard токен, исключая расхождения между `current` и фактической работой.
- [x] Обеспечить, что все entrypoint'ы получают сессию через lease, без прямого `current(.llm)`; добавляем проверки id/version и fallback, если сессия уже сменена.
- [x] Реализовать барьер переключения провайдеров: `CapabilitySessionRegistry` дожидается завершения активных lease (или отменяет их контролируемо), прежде чем поднимать новую сессию.
- [x] После появления lease/барьеров убрать зависимость `LocalMessageRequest`/`InferenceRequest` от явного `ProviderSnapshot`, опираясь на контекст, возвращаемый клиентом.
- [x] Обновить `InferenceRunner` для работы через `CapabilitySessionsClient.withLlmSession`: убрать `SessionKey`/`registry.acquire`, запускать event-loop через новый клиент, корректно обрабатывать `SessionState` переходы и обеспечивать повторный запуск после ошибок.

#### D5 – Server-backed inference и ChatClient
- **Контракты и клиенты**
- [x] Переписать `ServerBackedMessageStageRequest`/`ServerBackedMessageSubmitRequest` на `ProviderSnapshot` + `connectionId` (если требуется); обновить `Valdis/Core/Dependencies/ServerBackedMessageFacetClient.swift` и тестовые стора.
- [x] Переработать `ChatClient` (`Valdis/Core/Dependencies/ChatClient.swift`): хранить `ProviderSnapshot` и `SessionState`, использовать `CapabilitySessionsClient.withLlmSession` для `submit/cancel`, заменить `requiresConnection(descriptor:)` на вычисление по `SessionState`, обрабатывать события через новую подписку (без `registry.release`).
- **ServerBackedMessageFacet**
- [x] Обновить `ServerBackedMessageFacet` для работы с новым `ChatClient`: убрать `setConversationDescriptor`, использовать `ProviderSnapshot`, прокидывать `connectionId`/`SessionState`, регистрировать cancel при disconnect и приоритетно очищать temp history.
- [x] Пересобрать обработку temp history/queue так, чтобы она не зависела от legacy `SessionKey`; убедиться, что повторные submit не дублируют cancel.
- [x] Обсудить реконнекты и `connectionId` вместе с управлением инференсом; финальное решение задокументировано в `docs/architecture/inference.md`.

#### D6 – Realtime и отправка сообщений
- [x] Удалить `SessionsClient` из `Valdis/ServerRuntime/RealtimeRoutes.swift`: `provider.probe`/`provider.tags` используют `CapabilitySessionsClient`, локальные запросы создают `LocalMessageRequest` с `ProviderSnapshot`.
- [x] Переписать realtime хендлеры `conversation.response.create`/`conversation.items.create`, чтобы они запрашивали `ProviderSnapshot`/`SessionState` у selection/registry и работали с новым API; синхронизировать с `BeforeDisconnectRegistry`.
- [x] Обновить `Valdis/Features/ChatConversation/ChatConversationFeature.swift` и связанные эффекты: отказаться от `ProviderDescriptor`, ориентироваться на `SessionState.requiresConnection`, использовать новые клиенты для локального и server-backed отправления.
- [x] Проверить прочие entrypoints (например, `Valdis/Core/v2/Conversations/Facets/LocalMessageFacet.swift` ingestion из realtime) на отсутствие скрытых зависимостей от descriptor.

#### D7 – Тесты и документация
- [x] Обновить существующие тесты под новые контракты (`ValdisTests/v2/Conversations/LocalMessageFacetTests.swift`, `ValdisTests/v2/Chat/ChatClientTests.swift`, `ValdisTests/v2/Conversations/ServerBackedMessageFacetTests.swift`, `ValdisTests/RealtimeRoutesTests.swift`, `ValdisTests/v2/Chat/ChatConversationFeatureTests.swift`), добавить кейсы на cancel по before-disconnect и повторный submit после reconnect. ✅ «submit after reconnect» — `ChatConversationFeatureTests.testFlushBufferedMessagesAfterReconnectSubmits`, `LocalMessageFacetTests.testStartResponseRecoversAfterSessionReconnect`, `ChatClientTests.testSubmitRecoversAfterSessionReconnect`, `ServerBackedMessageFacetTests.testSubmitReacquiresSessionAfterReconnect`, `RealtimeRoutesTests.testHandleConversationResponseCreateRecoversAfterProviderReconnect`; ✅ before-disconnect: `RealtimeRoutesTests.testBeforeDisconnectCancelsLocalFacet`, `LocalMessageFacetTests.testBeforeDisconnectCancellationLeavesActiveInferencesIntact`, `ChatClientTests.testCancelActiveByConnectionCancelsAllResponses`, `ServerBackedMessageFacetTests.testDisconnectHookCancelsAllConversationsForConnection`.`
- [x] Добавить smoke/integration проверки для новой цепочки (например, end-to-end тест inference через realtime), убедиться, что legacy guard корректно переключает пути. ✅ `RealtimeRoutesIntegrationTests` покрывает happy-path realtime → facet → inference runner и гарантирует, что сервер-бэкенд провайдеры блокируются guard'ом.
- [x] Обновить `docs/changelog.md`, архитектурные заметки и dev-гайды: описать новую зависимость от `CapabilitySessionsClient`, перечислить оставшиеся временные адаптеры и сроки их удаления.
- [x] Провести анализ слоя и обновить карту зависимостей.
- [x] Подготовить план миграции и чеклист реализации.
- [x] Выполнить реализацию, задокументировать результат и обновить changelog.
- [x] Перенести ответы ассистента на новый канал `response.create` по плану `docs/tasks/inference-response-channel.md`.
- [x] Обновить `docs/changelog.md` и гайды, отразив новый поток данных, перечислив оставшиеся временные адаптеры и сроки их удаления.

### Stage E – Chat & KeepAlive слой
- [x] Провести анализ слоя и обновить карту зависимостей.
- [x] Подготовить план миграции и чеклист реализации.
- [x] Выполнить реализацию, задокументировать результат и обновить changelog.
- [x] Свести `RealtimeObserverFeature`, `HistoryPipeline` и `SessionKeepAliveFeature` к тонким адаптерам над Session API (без legacy клиентов) и финализировать их использование в `ChatRootFeature`/`ChatConversationFeature`.
- [x] Обновить `docs/changelog.md` и гайды, отразив новый поток данных, перечислив оставшиеся временные адаптеры и сроки их удаления.

#### E1 – Анализ слоя
- **Зависимости realtime:** `RealtimeObserverFeature` больше не импортирует service-уровни — он подписывается на `CapabilitySessionsClient.observe(.llm)`, при смене `connectionId` берет `transportConnection().events()` и прокидывает envelopes в делегат (`Valdis/Features/ChatRoot/RealtimeObserverFeature.swift`). Единственная внешняя зависимость — TCA-витрина `ChatRootFeature`, где `RealtimeObserverFeature` ограничен жизненным циклом root-экрана.  
- **История:** `HistoryPipelineActor` слушает `CapabilitySessionsClient.observe(.history)` и регистрирует `beforeDisconnect` хуки внутри собственного актора, транслируя только `HistoryPipelineEvent` в чат (`Valdis/Core/v2/History/HistoryPipeline.swift`). Legacy `HistorySessionObserver` удалён, карта зависимостей теперь `CapabilitySessionsClient → HistoryPipeline → ChatRoot`.  
- **Keep-alive:** `SessionKeepAliveClient` и вложенный редьюсер `ChatRoot.SessionKeepAliveFeature` работают исключительно с `CapabilitySessionsClient.reset(.llm)` и больше не имеют ссылок на `LegacySessionRegistry` или `SessionKey` (`Valdis/Core/Dependencies/SessionKeepAliveClient.swift`, `Valdis/Features/ChatRoot/ChatRootFeature.swift`).  
- **Chat состояние:** `ChatConversationFeature`/`ChatRoot.SessionCoordinator` используют только `ProviderSnapshot`/`SessionState` и клиентов TCA (`ChatClient`, `CapabilitySessionsClient`, `HistoryPipeline`). Provider descriptors и временные сторы окончательно вычищены.  
- **Оставшиеся адаптеры:** единственный временный слой — selection → realtime (`SelectionContextProvider`), который планируем снять в Stage F/G; других legacy клиентов в Chat & KeepAlive больше нет.

#### E2 – План миграции
1. **Realtime слой** — оставить в UI только адаптер над `CapabilitySessionsClient`: `RealtimeObserverFeature` слушает `.llm`, поднимает события `opened/closed` и ретранслирует envelopes без прямых вызовов к сервисам или агентам.  
2. **History pipeline** — вынести наблюдение за capability, хук и reset в актор; `ChatRoot` подписывается на `HistoryPipeline.events()` и реагирует синком/перезагрузкой.  
3. **Session keep-alive** — заменить refcount-логику на `SessionKeepAliveClient` поверх `CapabilitySessionsClient.reset(.llm)` и интегрировать её во вложенный редьюсер SessionCoordinator.  
4. **Bootstrap/chat reducers** — гарантировать, что `ChatConversationFeature` и `SessionCoordinator` читают `ProviderSnapshot` из клиентов и не создают legacy дескрипторы; history/keep-alive/observer остаются независимыми scope'ами.  
5. **Документация и changelog** — зафиксировать новую карту зависимостей и перечислить оставшиеся временные адаптеры (selection → realtime), обозначив срок снятия в Stage F/G.

#### E3 – Реализация и результаты
- `RealtimeObserverFeature` и его тесты обновлены: только `CapabilitySessionsClient` используется, эффекты заворачиваются в cancel IDs, события публикуются делегатам без побочных зависимостей.  
- `HistoryPipelineClient.live` создаёт `HistoryPipelineActor`, который подписывается на `CapabilitySessionsClient.observe(.history)`, управляет hook'ами и отправляет `syncRequested` при смене провайдера/phase; `ChatRootFeature.historyPipelineEffect()` подключает поток и сбрасывает историю без участия SwiftUI lifecycle.  
- `SessionKeepAliveClient` — актор `SessionKeepAliveManager` ведёт refcount по `ProviderSnapshot.id` и вызывает `capabilitySessions.reset(.llm)` при обнулении, а `ChatRoot.SessionKeepAliveFeature` управляет retain/release в зависимости от `connectionType`.  
- `ChatConversationFeature`/`SessionCoordinator` теперь получают providers только из `chatSelection`/`CapabilitySessionsClient` и полностью завязаны на `SessionState` сигналы; history/keep-alive/observer подключены как отдельные scope'ы.  
- Документация обновлена: этот раздел описывает карту зависимостей, `docs/CHANGELOG.md` содержит запись “Stage E – Chat & KeepAlive completion” с перечислением эффектов, а архитектурный гайд в разделе “Chat dependency clients” уже отражает маршрутизацию — добавлены ссылки на новые компоненты. Оставшийся временный адаптер `SelectionContextProvider → CapabilitySessionsClient` отмечен к удалению в Stage F/G.


### Stage F – Switch consumers & cleanup
- [x] Перенести selection-пайплайн на `SelectionFeature`/`SelectionClient`, удалив `SelectionContext`, `SelectionContextProvider` и `SelectionWindowLifecycle`; документировать поток данных и покрыть актор тестами.【F:Valdis/Features/Selection/SelectionFeature.swift†L1-L94】【F:Valdis/Core/Dependencies/SelectionClient.swift†L1-L188】【F:ValdisTests/SelectionClientTests.swift†L1-L174】
- [x] Для каждого слоя снять legacy адаптеры, удалить оставшиеся вызовы `ProviderDescriptor` вне selection/registry: `LocalMessageFacet` и realtime маршруты напрямую используют `CapabilitySessionsClient`/`InferenceSessionsClient`, так что дескрипторы и v1-адаптеры больше не фигурируют в ingestion/routing коде.【F:Valdis/Core/v2/Conversations/Facets/LocalMessageFacet.swift†L1-L107】【F:Valdis/ServerRuntime/RealtimeRoutes.swift†L5-L149】
- [x] Перевести Chat, history, keep-alive на новую реализацию без временных API и двойных путей: чатовый bootstrap/keep-alive работают поверх `CapabilitySessionsClient` и `ChatSelectionClient`, а history-пайплайн слушает только registry state.【F:Valdis/Features/ChatRoot/ChatRootFeature.swift†L349-L401】【F:Valdis/Features/ChatRoot/ChatRootFeature.swift†L520-L643】【F:Valdis/Core/v2/History/HistoryPipeline.swift†L22-L190】
- [x] Удалить старый pipeline и дев-конфиги, убедившись что временные guard'ы сняты: `ValdisApp` оборачивает UI `SelectionGateView`, передавая зависимости через `withDependencies` вместо SwiftUI environment shims.【F:Valdis/ValdisApp.swift†L505-L548】
- [x] Свести `CapabilitySessionRegistryClient` к инфраструктурному API (фичи работают только через клиентов/снапшоты, без прямых `*_Session()` геттеров). Клиент создаётся и удерживается только внутри `ValdisApp`, а фичи получают `CapabilitySessionsClient`/`InferenceSessionsClient`.【F:Valdis/ValdisApp.swift†L129-L199】
- [x] Обновить `docs/changelog.md` и гайды, отразив новый поток данных, перечислив оставшиеся временные адаптеры и сроки их удаления.【F:docs/tasks/selection.md†L3-L29】【F:docs/CHANGELOG.md†L1-L15】

### Stage G – Cleanup & regression hardening
- [x] Пройтись по тестам: обновить snapshots, добавить покрытия на `beforeDisconnect` и события смены режима. *(Покрыто зондами `ValdisTests/v2/History/HistoryPipelineTests.swift`, проверяющими, что history-pipeline реагирует на смену провайдера/фазы, вызывает `resetState`, регистрирует before-disconnect хуки и не испускает события в локальном режиме.)*
- [x] Удалить ненужные клиенты (`SessionsClient`, временные state поля в фичах) — `SessionsClient` удалён; оставшиеся state-поля пересмотрим в Stage E.
- [x] Обновить документацию (architecture, setup guides) по окончательному состоянию. *(Обновлена `docs/architecture/sessions.md`: зафиксирован финальный контракт history-pipeline — наблюдение `CapabilitySessionsClient.observe(.history)`, before-disconnect хуки и гейт по `AppSettingsFeature.isLocalRealtimeServerEnabled`.)*

### Stage Z – Legacy session removal
- [x] Выпилить прямые обращения к `selection.llm`/`selection.llmProvider` в UI, realtime и setup-экранах; заменить на источники `CapabilitySessionsClient`/`InferenceSessionsClient`. *(Features and runtime now subscribe to `CapabilitySessionsClient` — see `Valdis/Features/ChatRoot/ChatRootFeature.swift:221`, `Valdis/Features/Setup/SetupTabsFeature.swift:193`, `Valdis/ServerRuntime/RealtimeRoutes.swift:14`.)*
- [x] Удалить `SelectionContext` из DI-графа realtime-сервера и сервисов, которые полагаются на legacy guard'ы (`RealtimeRoutes`, `RealtimeServerRunner`, `LocalMessageFacet`). *(No code references remain; dependencies read selection snapshots through `ChatSelectionClient` while routing all lifecycle via session clients.)*
- [x] Перенести остаточные проверки готовности провайдера на `SessionState`/`ProviderSnapshot`, убрать временные адаптеры между selection и registry. *(Readiness and gating flow through session state, e.g. `Valdis/Core/v2/Conversations/Facets/LocalMessageFacet.swift:18-120`, `Valdis/ServerRuntime/RealtimeRoutes.swift:294-335`, `Valdis/Features/ChatConversation/ChatConversationFeature.swift:527-575`.)*
- [x] Пройтись по коду и тестам, удалив `ProviderDescriptor` и API legacy-сессий; обновить фикстуры и документацию. *(`rg -n "ProviderDescriptor"` now matches documentation only — runtime/tests operate on `ProviderSnapshot`/`SessionState`.)*
- [x] Очистить `CapabilitySessionRegistry`: убрать fallback к selection, удалить временные методы/события и зафиксировать финальную публичную поверхность. *(The registry surface is limited to `updateSelection`, `events`, and `reset`, all consumed through `CapabilitySessionsClient.live`; see `Valdis/Core/v2/Sessions/CapabilitySessionRegistry.swift:321-479`.)*
- [x] Обогатить `StorageSelectionClient` чтением снапшотов/потоков и на его базе реализовать `SetupSelectionClient`, чтобы Setup/UI получали выбор без `SelectionContext`.
- Финальный чеклист:
    - [x] UI и realtime используют только `CapabilitySessionsClient`/`InferenceSessionsClient`; прямых `SelectionContext` вызовов нет. *(см. `Valdis/Features/ChatRoot/ChatRootFeature.swift:221`, `Valdis/Features/ChatConversation/ChatConversationFeature.swift:527-611`, `Valdis/ServerRuntime/RealtimeRoutes.swift:14-120`).*
    - [x] `SelectionContextProvider` удалён из DI, сторожи читают `SessionState`. *(Нет упоминаний `SelectionContext`/`SelectionContextProvider`; history/keep-alive основаны на `CapabilitySessionsClient.observe`, напр. `Valdis/Core/v2/History/HistoryPipeline.swift:96-187`, `Valdis/Core/v2/History/HistoryClient.swift:126-216`).*
    - [x] Модульные/интеграционные тесты работают через новые клиенты. *(например, `ValdisTests/v2/Chat/ChatConversationFeatureTests.swift`, `ValdisTests/RealtimeRoutesTests.swift`, `ValdisTests/v2/History/HistoryPipelineTests.swift`, `ValdisTests/v2/Conversations/LocalMessageFacetTests.swift` — все подменяют `capabilitySessions`/`inferenceSessions`).*
    - [x] Адаптеры между selection и registry удалены, DI теперь проходит через `ChatSelectionClient` + session клиенты; `CapabilitySessionRegistryClient` не инжектится. *(См. `Valdis/Core/Dependencies/ChatSelectionClient.swift:12-90`; `rg -n "capabilitySessionRegistryClient"` показывает единственное создание внутри `ValdisApp` без дальнейшего DI).*
    - [x] `CapabilitySessionRegistry` очищен: никаких ссылок на legacy selection API, клиенты работают на `SessionState`. *(см. `Valdis/Core/v2/Sessions/CapabilitySessionRegistry.swift:321-479` и дополнительные файлы `+History/LLM/STT/TTS` — только `CapabilitySessionSelection` снапшоты и state registry).*
    - [x] Storage/Setup используют `StorageSelectionClient` для чтения/записи, а runtime проверен на чистом registry API. *(см. `Valdis/Core/Dependencies/StorageClients.swift:10-120` и `Valdis/Features/Setup/SetupTabsFeature.swift:193-236`; `SetupSessionsClient.live` и `SessionKeepAliveClient.live` получают только `CapabilitySessionsClient`.)*

## Open questions
- Нужно ли ретранслировать `mode` до уровня UI через Dependencies, или достаточно expose на сессии?
  - Решение: `mode` поднимаем в зависимости, потому что в UI уже есть сценарии, завязанные на режиме (как минимум setup button и индикация локального/удалённого пути). При этом сам раннер/сессия продолжает держать актуальное значение и считается источником правды.
- Нужен ли фича-флаг для отката?
  - Решение: нет. Переходим на `currentConnectionId` + `beforeDisconnect` без feature-флагов, переписывая фичи последовательно. Это допустимо, потому что (1) не поддерживаем два режима одновременно, (2) проект до-MVP и допускает breaking changes, (3) один контур разработки без параллельных команд, (4) протаскивание флагов через DependencyValues/TCA ради временного периода создаст лишнюю связанность. Пункт (1) уже реализован.
- План тестирования при поочередном переводе модулей (интеграционные vs. юнит).
  - Решение: тестовую стратегию строим слоями: (1) сперва юнит-тесты на инфраструктуру (`currentConnectionId`, `beforeDisconnect`, снятие хендлеров, `cancelAll(for:)`), (2) старые интеграционные тесты временно отключаем, чтобы не падали на старых сигнатурах, (3) каждую мигрированную фичу сопровождаем обновлённой интеграцией под новый контракт, (4) после перевода 2–3 ключевых фич добавляем сквозные сценарии уровня «submit → смена провайдера → beforeDisconnect → новый submit».

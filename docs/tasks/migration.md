# Descriptor-free session pipeline migration

> TODO checklist: отмечаем каждый завершённый пункт галочкой прямо в этом документе.
> Каждое завершённое изменение сопровождаем записью в `changelog.md`.

## Target state
- [ ] `ProviderDescriptor` создаётся и управляется только selection/registry.
- [ ] `CapabilitySessionRegistry` публикует изменение активных провайдеров, хранит метаданные режима и реализует `beforeDisconnect` хук.
- [ ] Фичи и клиенты работают через `CapabilitySessionRegistry`/session API, не конструируют `ProviderDescriptor`, используют свойства сессии (например, `mode`, `requiresConnection`).
- [x] Setup-UI обновляет selection и читает состояние из registry; временные `SessionsClient` проверки отсутствуют.
- [ ] Один конвейер запуска сессий, без параллельных реализаций после миграции.
- [ ] UI не передаёт `ProviderDescriptor` в инфраструктурные клиенты ни при каких условиях.

## Guiding principles
1. Параллельная реализация допускается только на время миграции и скрывается флагом/инъекцией.
2. Все события смены selection/эвикшены/ручные перезапуски проходят через единый `beforeDisconnect` в registry.
3. Никаких `ensure*`/`recreate*` API в публичных сервисах: lifecycle целиком в registry/ConnectionEntry, наружу торчат только события и снапшоты.
4. После завершения работ старый pipeline удаляется целиком.
5. Новый pipeline не использует `ProviderDescriptor`; убедиться, что он остаётся только в легаси-адаптерах на время перехода.

## Rollout plan

### Stage A – Инфраструктурная подготовка
- [x] Добавить в `CapabilitySessionRegistry` публичные уведомления:
  - [x] событие «активный descriptor по capability изменился» (даже если descriptor — временный API);
  - [x] `beforeDisconnect` hook, вызываемый перед клиентским teardown (reset, смена selection, idle eviction).
- [x] Ввести `ConnectionEntry` в registry (по capability, под активным `currentConnectionId`): статус (`connecting/connected/failed`), `revision`, атомарные переключения `currentConnectionId` без промежуточного `idle`, публикация `SessionStateChanged` после заполнения метаданных.
- [x] Добавить `SessionState` поток (новый `CapabilitySessionStateRegistry` в акторе) и хранить lifecycle через `ConnectionEntry`; события `CapabilitySessionEvent` доступны клиентам.
- [x] Перевести registry и клиентов на единый `ProviderSnapshot` (без промежуточных DTO) и убедиться, что `ProviderDescriptor` остаётся только в легаси адаптерах.
- [x] Зафиксировать требования к мостам в legacy (`ChatClient`, keep-alive): при любом релизе они вызывают `LegacySessionRegistry.reset` для capability, чтобы не оставлять фоновые сессии.
- [x] Пометить легаси API (`ProviderDescriptor`, `CapabilitySessionStateRegistry`, `llm/stt/ttsSession`, `existing*`, `ensureSession`) как deprecated.
- [x] Обновить `ChatClient`, `SessionKeepAliveManager`, history/runtime сервисы, чтобы они слушали эти уведомления, сохранив существующие ручные вызовы до завершения миграции (временный guard вместо фича-флага).
- [x] Пометить `CapabilitySessionRegistry`/`CapabilitySessionRegistryClient` как deprecated; дальнейшие этапы миграции используют потоки `CapabilitySessionStateRegistry` и capability-специфические адаптеры без этого фасада.

- [x] Зафиксировать карту слоёв и критерии «готово», согласовать адаптеры на время миграции:
  - **History** – `Core/v2/ChatShell`, `HistoryProviderFactory`, `HistorySyncRequestDispatcher`, связанные SwiftUI. ✅ Перенесли orchestration в `HistoryPipeline`, всё работает на snapshots/SessionState.
  - **Setup** – `Valdis/Features/Setup/**`, `SetupHealthRunner`, `SelectionContextProvider`, `SelectionBootstrapper`, `AppSettings`, клиенты `SessionsClient`, selection/storage. Особенность: много прямых `ProviderDescriptor`; переводим первым, вводим snapshots/SessionState, legacy (`SessionsClient`, health) оставляем через адаптеры. После завершения подготавливаем lint/ревью-правила, но не включаем до финала слоя.
  - **Inference** – `Core/v2/Conversations/LocalMessageFacet`, `Core/v2/Inference/InferenceRunner`, `Core/Dependencies/ChatClient`, `ServerBackedMessageFacet`, `ServerRuntime/RealtimeRoutes`, realtime bridges, TCA эффекты отправки. После Setup переводим на `ProviderSnapshot`/SessionState, `LegacySessionRegistry`/legacy `ChatClient` получают дескриптор через адаптер.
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
  - **Views & components:** SwiftUI-слои (`OllamaModelSetupView`, `OllamaSetupView`, `ServerBackedSetupView`, `WhisperSetupView`, `AppleTTSSetupView`) создают `ProviderDescriptor.init(snapshot:)` перед передачей в редьюсеры, тем самым дублируя конвертацию снапшотов.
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
> Будет детализирован после завершения Stage C. Повторим цикл: анализ → план → реализация.
- [ ] Провести анализ слоя и обновить карту зависимостей.
- [ ] Подготовить план миграции и чеклист реализации.
- [ ] Выполнить реализацию, задокументировать результат и обновить changelog.
- [ ] Перенести ответы ассистента на новый канал `response.create` по плану `docs/tasks/inference-response-channel.md`.
- [ ] Обновить `docs/changelog.md` и гайды, отразив новый поток данных, перечислив оставшиеся временные адаптеры и сроки их удаления.

### Stage E – Chat & KeepAlive слой
> Заполняется после завершения Stage D.
- [ ] Провести анализ слоя и обновить карту зависимостей.
- [ ] Подготовить план миграции и чеклист реализации.
- [ ] Выполнить реализацию, задокументировать результат и обновить changelog.
- [ ] Свести `RealtimeObserverFeature`, `HistoryPipeline` и `SessionKeepAliveFeature` к тонким адаптерам над Session API (без legacy клиентов) и финализировать их использование в `ChatRootFeature`/`ChatConversationFeature`.
- [ ] Обновить `docs/changelog.md` и гайды, отразив новый поток данных, перечислив оставшиеся временные адаптеры и сроки их удаления.


### Stage F – Switch consumers & remove flag
- [ ] Для каждого слоя снять legacy адаптеры, удалить оставшиеся вызовы `ProviderDescriptor` вне selection/registry.
- [ ] Перевести Chat, history, keep-alive на новую реализацию без временных API и двойных путей.
- [ ] Удалить старый pipeline и дев-конфиги, убедившись что временные guard'ы сняты.
- [ ] Свести `CapabilitySessionRegistryClient` к инфраструктурному API (фичи работают только через клиентов/снапшоты, без прямых `*_Session()` геттеров).
- [ ] Обновить `docs/changelog.md` и гайды, отразив новый поток данных, перечислив оставшиеся временные адаптеры и сроки их удаления.

### Stage G – Cleanup & regression hardening
- [ ] Пройтись по тестам: обновить snapshots, добавить покрытия на `beforeDisconnect` и события смены режима.
- [ ] Удалить ненужные клиенты (`SessionsClient`, временные state поля в фичах).
- [ ] Обновить документацию (architecture, setup guides) по окончательному состоянию.

## Open questions
- Нужно ли ретранслировать `mode` до уровня UI через Dependencies, или достаточно expose на сессии?
  - Решение: `mode` поднимаем в зависимости, потому что в UI уже есть сценарии, завязанные на режиме (как минимум setup button и индикация локального/удалённого пути). При этом сам раннер/сессия продолжает держать актуальное значение и считается источником правды.
- Какой механизм feature-flagging использовать (DependencyValues, build config, runtime toggle)?
  - Решение: переходим на `currentConnectionId` + `beforeDisconnect` без feature-флагов, переписывая фичи последовательно. Это допустимо, потому что (1) не поддерживаем два режима одновременно, (2) проект до-MVP и допускает breaking changes, (3) один контур разработки без параллельных команд, (4) протаскивание флагов через DependencyValues/TCA ради временного периода создаст лишнюю связанность. Пункт (1) уже реализован.
- План тестирования при поочередном переводе модулей (интеграционные vs. юнит).
  - Решение: тестовую стратегию строим слоями: (1) сперва юнит-тесты на инфраструктуру (`currentConnectionId`, `beforeDisconnect`, снятие хендлеров, `cancelAll(for:)`), (2) старые интеграционные тесты временно отключаем, чтобы не падали на старых сигнатурах, (3) каждую мигрированную фичу сопровождаем обновлённой интеграцией под новый контракт, (4) после перевода 2–3 ключевых фич добавляем сквозные сценарии уровня «submit → смена провайдера → beforeDisconnect → новый submit».

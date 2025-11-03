# Descriptor-free session pipeline migration

> TODO checklist: отмечаем каждый завершённый пункт галочкой прямо в этом документе.
> Каждое завершённое изменение сопровождаем записью в `changelog.md`.

## Target state
- [ ] `ProviderDescriptor` создаётся и управляется только selection/registry.
- [ ] `CapabilitySessionRegistry` публикует изменение активных провайдеров, хранит метаданные режима и реализует `beforeDisconnect` хук.
- [ ] Фичи и клиенты работают через `CapabilitySessionRegistry`/session API, не конструируют `ProviderDescriptor`, используют свойства сессии (например, `mode`, `requiresConnection`).
- [ ] Setup-UI обновляет selection и читает состояние из registry; временные `SessionsClient` проверки отсутствуют.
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
  - **History** – `Core/v2/ChatShell`, `HistoryProviderFactory`, `HistorySyncRequestDispatcher`, связанные SwiftUI. Миграция: потребление snapshot/SessionState и перенос orchestration из selection. В след. шаге — вынести историю в отдельный актор (`HistoryPipeline`), чтобы ChatRoot/SwiftUI перестали участвовать в lifecycle.
  - **Setup** – `Valdis/Features/Setup/**`, `SetupHealthRunner`, `SelectionContextProvider`, `SelectionBootstrapper`, `AppSettings`, клиенты `SessionsClient`, selection/storage. Особенность: много прямых `ProviderDescriptor`; переводим первым, вводим snapshots/SessionState, legacy (`SessionsClient`, health) оставляем через адаптеры. После завершения подготавливаем lint/ревью-правила, но не включаем до финала слоя.
  - **Inference** – `Core/v2/Conversations/LocalMessageFacet`, `Core/v2/Inference/InferenceRunner`, `Core/Dependencies/ChatClient`, `ServerBackedMessageFacet`, `ServerRuntime/RealtimeRoutes`, realtime bridges, TCA эффекты отправки. После Setup переводим на `ProviderSnapshot`/SessionState, `LegacySessionRegistry`/legacy `ChatClient` получают дескриптор через адаптер.
  - **Capability selection pipeline** – цель: убрать зависимость `CapabilitySessionRegistry.updateSelection` от SwiftUI сцены. После переноса history reducers на SessionState: вытащить `SelectionContext` из SwiftUI-провайдера в актор/service, запускать `updateSelection` без `SelectionWindowLifecycle`, а UI оставить наблюдателем. Учесть health-checkи и legacy keep-alive при замене.
- **Chat & KeepAlive** – `Features/ChatRoot`, `Features/ChatConversation`, `Features/ChatRoot/RealtimeObserverFeature.swift`, `Features/ChatRoot/HistorySessionObserverFeature.swift`, `Features/ChatRoot/ChatRootFeature.SessionKeepAliveFeature`, `SessionKeepAliveClient`, чатовые координации, keep-alive. Заключительный этап: reducers и клиенты используют snapshot/SessionState, legacy пути закрыты; после этого Stage G снимает адаптеры и удаляет `ProviderDescriptor` из фич.

### Stage B – History слой *(должен быть завершён до старта Stage C/D)*
- [ ] Завершить оставшиеся работы по истории из `docs/tasks/history-replay-after-disconnect.md`, сохранив достигнутый пайплайн (Phase 1–5 см. `docs/tasks/done/history-migration.md`).
- [ ] Развернуть `HistoryPipeline` (актор/сервис), который подписывается на `CapabilitySessionsClient.observe(.history)`, управляет before-disconnect hook'ами и отдаёт команды в `ChatRoot`/исторические фичи (`HistorySessionObserverFeature` теперь подключает хуки, актор должен стать единой точкой orchestration).
- [ ] Перенести историю из `ChatRootFeature` и selection-провайдера в этот актор; убрать `HistorySessionObserverFeature`, оставив только прямую маршрутизацию сигналов через HistoryPipeline. Удалить оставшиеся зависимости от SwiftUI lifecycle.
- [ ] Зафиксировать архитектурную границу: HistoryPipeline отвечает только за durable sync/replay и статус, а запуск `response.create`, инференс и будущие STT/TTS действия остаются в Messaging слое (`ServerBackedMessageFacet`/`LocalMessageFacet`). Это позволит избежать превращения history-пайплайна в «god object» при расширении каналов.
- [ ] Обновить тесты и документацию (архитектура, changelog) по новому history-пайплайну.
- [ ] Реализовать разделение durable history и командного канала по плану `docs/tasks/done/history-durable-sync.md`.

### Stage C – Setup слой (анализ → план → реализация)
- [ ] **Stage C завершён:** setup UI/health/selection работают только через snapshots/`SessionState`, legacy доступ остаётся внутри временных адаптеров (см. раздел C3).

#### C1 – Анализ setup слоя
- [x] Проинвентаризировать все обращения Setup-редьюсеров и UI к `ProviderDescriptor`, `SessionsClient`, `LegacySessionRegistry` (`Valdis/Features/Setup/**`, `SetupHealthRunner`).
- [x] Подтвердить текущие точки входа selection → capability sessions (`SelectionContextProvider`, `SelectionWindowLifecycle`) и зависимости health checks от активных сессий.

#### C2 – План setup слоя
- [x] Согласовать целевые адаптеры (`SetupSessionsClient`, расширение `SelectionContext`, обновлённый `SetupDisplayContext`) и задокументировать их обязанности.
- [x] Зафиксировать критерии готовности слоя и структуру чеклиста реализации (раздел B3) вместе с требованиями к changelog.

#### C3 – Инфраструктура и история

- **Инфраструктура и адаптеры**
- [ ] **НЕ РАСШИРЯЕМ ЛЕГАСИ.** Любые предложения по совместимости или правкам в легаси-пути обязательно сначала согласовываем с владельцем задачи.
- [x] **Infrastructure task:** допилить `CapabilitySessionStateRegistry` по спецификации (`docs/tasks/client-and-disconnects.md`).
- [x] **Infrastructure task:** реализовать `CapabilitySessionsClient` по спецификации (`docs/tasks/client-and-disconnects.md`), включив `current/observe`, `with*Session`, регистрационные хуки и запрещая дополнительные клиентов.
- [x] Ввести единый `CapabilitySessionsClient`, работающий поверх `CapabilitySessionStateRegistry`, с API:
  - `observe(_:)` / `current(_:)` — чтение и подписка на `SessionState` по capability;
  - `withLlmSession` / `withSttSession` / `withTtsSession` — доступ к уже поднятой сессии без `ProviderDescriptor`, используя актуальный `ConnectionEntry`.
  - `addBeforeDisconnectHook` / `removeBeforeDisconnectHook` — awaitable хуки, привязанные к `(capability, connectionId)`; registry ждёт их завершения только для контролируемых disconnect'ов и не блокируется на внешних сбоях.
- [x] Подключить новый клиент в `SelectionContextProvider`: использовать `observe` для стримов, `current` для onAppear, при этом не хранить `SessionState` внутри selection-слоя и не вводить вспомогательные сторы.
- [ ] **History capability branch:** работы вынесены в `docs/tasks/history-replay-after-disconnect.md`; приоритизируем этот документ, затем возвращаемся к чеклисту ниже.
- [ ] Документировать контракт: *Selection = намерение (выбранный provider)*, *SessionState = факт (runtime-состояние подключения)*; хранить `SessionState` в `SelectionContext` запрещено.
- [ ] При реализации ссылаться на `docs/tasks/client-and-disconnects.md` (канонический контракт); единственный допустимый клиент — `CapabilitySessionsClient`, который получает текущие подключения из реестра и не конструирует провайдеры вручную.

-**Миграция редьюсеров и UI**

#### C4 – Setup via selection only *(старт после завершения Stage B)*
- [ ] Подключить setup-фичи напрямую к `CapabilitySessionsClient` и последовательно переписать вызовы legacy API (`listModels`/`listVoices`/`probeConnection`/`download`) на новый контракт без ввода временного адаптера.
- [ ] В setup-фичах использовать данные `SessionState` (phase, requiresConnection, requiresRealtime, failure) напрямую из `CapabilitySessionsClient`, не создавая отдельные промежуточные DTO/сторы в Selection-слое.
- [ ] Переписать setup-экраны так, чтобы они только обновляли selection по capability (LLM, STT, TTS, History), без прямых обращений к legacy `SessionsClient`.
- [ ] Убедиться, что `CapabilitySessionRegistry`/новый `SessionRegistry` поднимают/роняют сессии автоматически по изменению selection и публикуют `SessionState` для всех четырёх capability.
- [ ] Обновить setup-редьюсеры, чтобы они читали `SessionState` через `sessions.observe(...)` и строили UI из `phase/requiresConnection/failure`, не храня сессии в состоянии фичи.
- [ ] Удалить из setup временные ручные проверки (`listModels`/`probe`/`download`) и заменить их на команды через живую сессию (`withLlmSession`, `withTtsSession`, `withHistorySession`).
- [ ] Перевести состояния и сайд-эффекты `LLMSelectionFeature`, `TTSSelectionFeature`, `WhisperSelectionFeature` на `ProviderSnapshot`/`SessionState`, обновить эффекты `runListModels`/`runListVoices`/`runDownload` на использование `SetupSessionsClient`, исключить хранение `ProviderDescriptor` и прямые обращения к `SessionsClient`.
- [ ] Обновить capability-редьюсеры (`OllamaSetupFeature`, `ServerBackedSetupFeature`, whisper/tts шаги) так, чтобы конфигурация и валидация использовали снапшоты и новый адаптер; операции изменения baseURL/credentials выполняются через storage + registry без ручной сборки дескрипторов.
- [ ] Обновить SwiftUI-вью (например, `WhisperSetupView`, `OllamaSetupView`, `TTSSetupView`) и вспомогательные стооры, чтобы передавать снапшоты/`SessionState` в редьюсеры, убрать вызовы `ProviderDescriptor.init(snapshot:)` и синхронизировать локальные биндинги с новым DTO.

- **Health и диагностика**
- [ ] Переписать `SetupHealthRunner` и связанные клиенты так, чтобы они получали `SessionState` из нового setup-стора/`CapabilitySessionStateRegistry` вместо `CapabilitySessionRegistryClient`; проверки используют `SessionState` (`phase`, `failure`, `requiresConnection`) и `setupSessions` адаптер вместо прямого `sessions.resolve*`, учитывая эвенты `beforeDisconnect` при выводе статуса.
- [ ] Переработать сообщения об ошибках и статусы health checks так, чтобы они ссылались на новые причины (`SessionDisconnectReason`) и подсвечивали расхождения selection ↔ session, фиксируя регрессии в логах.

**Тесты и документация**
- [ ] Обновить тестовые двойники в `ValdisTests/Setup/**`, добавить покрытие для `SetupSessionsClient` и проверку синхронизации `SessionState` (включая сценарии смены провайдера и ошибки подключения).
- [ ] Обновить `docs/changelog.md` и связанные руководства по setup: зафиксировать новый поток данных, перечислить временные адаптеры и отметить точки, где ещё остаётся legacy (`SessionsClient`), с датой планируемого удаления.

### Stage D – Inference слой
> Будет детализирован после завершения Stage C. Повторим цикл: анализ → план → реализация.
- [ ] Провести анализ слоя и обновить карту зависимостей.
- [ ] Подготовить план миграции и чеклист реализации.
- [ ] Выполнить реализацию, задокументировать результат и обновить changelog.
- [ ] Перенести ответы ассистента на новый канал `response.create` по плану `docs/tasks/inference-response-channel.md`.

### Stage E – Chat & KeepAlive слой
> Заполняется после завершения Stage D.
- [ ] Провести анализ слоя и обновить карту зависимостей.
- [ ] Подготовить план миграции и чеклист реализации.
- [ ] Выполнить реализацию, задокументировать результат и обновить changelog.
- [ ] Свести `RealtimeObserverFeature`, `HistorySessionObserverFeature` и `SessionKeepAliveFeature` к тонким адаптерам над Session API (без legacy клиентов) и финализировать их использование в `ChatRootFeature`/`ChatConversationFeature`.


### Stage F – Switch consumers & remove flag
- [ ] Для каждого слоя снять legacy адаптеры, удалить оставшиеся вызовы `ProviderDescriptor` вне selection/registry.
- [ ] Перевести Chat, history, keep-alive на новую реализацию без временных API и двойных путей.
- [ ] Удалить старый pipeline и дев-конфиги, убедившись что временные guard'ы сняты.
- [ ] Свести `CapabilitySessionRegistryClient` к инфраструктурному API (фичи работают только через клиентов/снапшоты, без прямых `*_Session()` геттеров).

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

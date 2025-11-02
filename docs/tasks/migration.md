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

### Phase 0 – Infrastructure scaffolding
- [x] Добавить в `CapabilitySessionRegistry` публичные уведомления:
  - [x] событие «активный descriptor по capability изменился» (даже если descriptor — временный API);
  - [x] `beforeDisconnect` hook, вызываемый перед клиентским teardown (reset, смена selection, idle eviction).
- [x] Ввести `ConnectionEntry` в registry (по capability, под активным `currentConnectionId`): статус (`connecting/connected/failed`), `revision`, атомарные переключения `currentConnectionId` без промежуточного `idle`, публикация `SessionStateChanged` после заполнения метаданных.
- [x] Добавить `SessionState` поток (новый `SessionRegistry` в акторе) и хранить lifecycle через `ConnectionEntry`; события `CapabilitySessionEvent` доступны клиентам.
- [x] Перевести registry и клиентов на единый `ProviderSnapshot` (без промежуточных DTO) и убедиться, что `ProviderDescriptor` остаётся только в легаси адаптерах.
- [x] Зафиксировать требования к мостам в legacy (`ChatClient`, keep-alive): при любом релизе они вызывают `LegacySessionRegistry.reset` для capability, чтобы не оставлять фоновые сессии.
- [x] Пометить легаси API (`ProviderDescriptor`, `SessionRegistry`, `llm/stt/ttsSession`, `existing*`, `ensureSession`) как deprecated.
- [x] Обновить `ChatClient`, `SessionKeepAliveManager`, history/runtime сервисы, чтобы они слушали эти уведомления, сохранив существующие ручные вызовы до завершения миграции (временный guard вместо фича-флага).

### Phase 1 – Snapshot bridges & layer-by-layer rollout
- [x] Зафиксировать карту слоёв и критерии «готово», согласовать адаптеры на время миграции:
  - **Setup** – `Valdis/Features/Setup/**`, `SetupHealthRunner`, `SelectionContextProvider`, `SelectionBootstrapper`, `AppSettings`, клиенты `SessionsClient`, selection/storage. Особенность: много прямых `ProviderDescriptor`; переводим первым, вводим snapshots/SessionState, legacy (`SessionsClient`, health) оставляем через адаптеры. После завершения подготавливаем lint/ревью-правила, но не включаем до финала слоя.
  - **Inference** – `Core/v2/Conversations/LocalMessageFacet`, `Core/v2/Inference/InferenceRunner`, `Core/Dependencies/ChatClient`, `ServerBackedMessageFacet`, `ServerRuntime/RealtimeRoutes`, realtime bridges, TCA эффекты отправки. После Setup переводим на `ProviderSnapshot`/SessionState, `LegacySessionRegistry`/legacy `ChatClient` получают дескриптор через адаптер.
  - **History** – `Core/v2/ChatShell`, `HistoryProviderFactory`, `HistorySyncRequestDispatcher`, `SelectionChangeMonitor`, связанные SwiftUI. Миграция: потребление snapshot/SessionState; адаптеры держат старый вариант до перевода Chat слоя.
  - **Chat & KeepAlive** – `Features/ChatRoot`, `Features/ChatConversation`, `SessionKeepAliveClient`, чатовые координации, keep-alive. Заключительный этап: reducers и клиенты используют snapshot/SessionState, legacy пути закрыты; после этого Phase 3 снимает адаптеры и удаляет `ProviderDescriptor` из фич.
- [ ] **Setup слой:** перевести setup UI/health/selection на snapshot/SessionState. Legacy клиенты (SessionsClient, health checks) используют локальные адаптеры. Результат задокументирован (чеклист + changelog) и указаны оставшиеся мосты.
- [ ] **Inference слой:** LocalMessageFacet, InferenceRunner, серверный pipeline работают через snapshot API. Legacy `ChatClient`/registry временно получают дескриптор через адаптер. Зафиксированы оставшиеся точки пересечения.
- [ ] **History слой:** ChatShell, history providers и связанные клиенты читают SessionState. Поддержка legacy оставлена через адаптеры до перевода Chat слоя. Чеклист и changelog обновлены.
- [ ] **Chat & KeepAlive слой:** Chat reducers, keep-alive клиенты и realtime мосты потребляют snapshot/SessionState. Legacy варианты закрыты и задокументированы.
- [ ] После миграции всех слоёв — включить ревью/линт правила, запрещающие новые публичные API с `ProviderDescriptor`, и поднять `mode`/родственные признаки в зависимости, чтобы UI не ходил к сессиям напрямую.

### Phase 2 – Setup via selection only
- [ ] Переписать Setup шаги: `Poke/Test` меняют selection, registry пересоздаёт сессии (запускать после полного перевода клиентов на `SessionState`).
- [ ] Удалить/засупрессить `SessionsClient` и любые «временные» сессии, перевести health-checks на чтение состояния из registry/keep-alive.
- [ ] Переключить Setup на новый pipeline, убедиться, что основной чат продолжает работать, и убрать временные fallback-вызовы (старые reset'ы, двойные code paths).

### Phase 3 – Switch consumers & remove flag
- [ ] Для каждого слоя снять legacy адаптеры, удалить оставшиеся вызовы `ProviderDescriptor` вне selection/registry.
- [ ] Перевести Chat, history, keep-alive на новую реализацию без временных API и двойных путей.
- [ ] Удалить старый pipeline и дев-конфиги, убедившись что временные guard'ы сняты.
- [ ] Свести `CapabilitySessionRegistryClient` к инфраструктурному API (фичи работают только через клиентов/снапшоты, без прямых `*_Session()` геттеров).

### Phase 4 – Cleanup & regression hardening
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

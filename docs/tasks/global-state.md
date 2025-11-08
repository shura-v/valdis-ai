## Capability global state pipeline

### Context
Мы уходим от локальных стейтов внутри транспортов и сессий. Вместо них мы держим один глобальный конвейер per capability: `Selection → Transport → Session`. Каждая стадия описывается собственным состоянием, доступным из UI и из оркестратора.
Главный принцип — **единый источник правды**. SelectionFeature отвечает только за выбор пользователя, CapabilityPipelineFeature отвечает за transport/session фазы и именно он диктует, что “готово” или “сломалось”. Не повторяем проверки, не реактивируем “на всякий случай” (если Selection уже гарантирует валидность, пайплайн не перепроверяет storage). Любая логика живёт в одном месте: derive history snapshot → пайплайн; решаем, что транспорт shared → пайплайн; UI показывает ошибки → использует `CapabilityTransportFailure.displayMessage`, а не строит тексты сам.

### Слои состояния
1. **CapabilitySelectionState** — канонический выбор пользователя (устройство, режим, дополнительные параметры). Этот слой триггерит остальной конвейер.
2. **CapabilityTransportState** — handshake и жизненный цикл транспорта. Хранится снаружи транспорта; сам транспорт репортит обновления в оркестр.
3. **CapabilitySessionState** — производное состояние, вычисляемое поверх `TransportState`. Если handshake полностью покрывает потребности, слой можно схлопнуть до простого `SessionViewModel`, который лишь транслирует `TransportState` в UI.

Все состояния лежат в `CapabilityPipelineState` и индексируются по capability id (`[CapabilityID: PipelineState]`). Хранилище — единый стор/актор, так что все вьюхи могут читать/подписываться через TCA без прямых ссылок на транспорт.

### Оркестратор (CapabilityPipelineCoordinator)
* реализован как reducer (`CapabilityPipelineFeature`), который получает действия (`Selection`, `Transport`, `Session`) и запускает/отменяет эффекты; сам код эффектов (start/stop транспорта) вынесен в dependency/клиенты;
* принимает события (`selectionChanged`, `transportEvent`, `sessionCommand`) и синхронно обновляет стор состояния;
* гарантирует, что изменение selection:
  * фиксируется в `CapabilitySelectionState`,
  * отправляет `stop()` текущему транспорту, переводя `TransportState` в `.stopping/.idle`,
  * после подтверждения запускает новый транспорт с контекстом selection и переводит его в `.connecting → .ready`;
* хранит минимальную бизнес-логику, акторизован (`actor`) и работает только с `Sendable` значениями;
* не позволяет транспортам держать приватный долгоживущий стейт — они лишь исполняют команды и репортят события назад через `@Sendable` callbacks.

### Стартовая реализация
`Valdis/Features/CapabilityPipeline/CapabilityPipelineFeature.swift` содержит каркас:
* state на capability с `CapabilitySelectionState`, `CapabilityTransportState`, `CapabilitySessionState`;
* `SelectionObservationClient` (новый dependency) отдаёт BehaviorSubject-поток per capability; на `.task` фича запускает `selectionObservation.observe(capability)` и диспатчит `selectionObserved(capability:)` без доп. гардов;
* минимальные переходы (каждое `selectionObserved` мгновенно блокирует транспорт при `nil` selection, ставит `.localReady` для on-device провайдеров, иначе `.idle`), а вычислимый `PipelineState.isReady` сообщает остальным слоям, что capability уже готов;
* `CapabilityTransportFailure` хранит причину и текст ошибки, чтобы UI не генерировал сообщения самостоятельно;
* `CapabilityPipelineStateClient` публикует каждый снапшот пайплайна в виде BehaviorStream, чтобы History/Chat могли читать новое состояние напрямую, не трогая `CapabilitySessionRegistry`.

### Поток событий
1. `SelectionObservationClient` отдаёт актуальный снапшот по capability → `selectionObserved`.
2. Координатор фиксирует selection, ставит транспорт в `.blocked` (если `nil`) или `.idle` и отправляет команду на остановку предыдущего транспорта.
3. После остановки создаёт/конфигурирует новый транспорт под `selection`.
4. Транспорт выполняет handshake и при каждом переходе (`connecting`, `ready`, `error`) уведомляет координатор.
5. Координатор обновляет `CapabilityTransportState` и, при необходимости, пересчитывает `CapabilitySessionState`.
6. UI получает новое состояние напрямую из стора без подписок на сами транспорты/сессии.

### UI интеграция
* Каждая SwiftUI вью скопит стор до конкретного `CapabilityPipelineState`.
* Любые кнопки/интеракции шлют действия в координатор на main actor.
* Никаких `WithViewStore`/`SwitchStore`: используем `@ObservableState` + стандартный SwiftUI control flow, хранение стора — на вью.

### План миграции
- [x] **Pipeline → CapabilitySessionsClient мост.** Добавили `CapabilityPipelineMirrorClient`, который зеркалирует `CapabilityPipelineFeature` в `CapabilitySessionStateRegistry`, так что любой `CapabilitySessionsClient.observe` продолжает получать обновления до завершения миграции.
- [ ] **Транспортный оркестратор.**
  - [x] `CapabilityPipelineFeature` теперь запускает и останавливает транспорты через `CapabilityTransportClient`, подписываясь на события (`connecting`, `ready`, `failed`, `stopped`) и обновляя state без локальных подписок на сессии.
  - [ ] Реализовать живые транспорты поверх LLM/history capability фабрик (shared websocket, reuse при serverBacked провайдерах).
  - [ ] Добавить перекачку connectionId/lease в HistoryClient/ChatClient, чтобы они брали его из пайплайна, а не из SessionRegistry.
- [ ] **History/Chat → Pipeline.**
  - [x] ChatRootFeature теперь читает соединение через `CapabilityPipelineStateClient.observe(.llm)` и перестал подписываться на `CapabilitySessionsClient.observe`.
  - [ ] HistoryClient/ChatClient и Setup‑фичи переводим на те же снапшоты, убирая зависимость от legacy registry.
- [ ] **Shared realtime связь.** Научить пайплайн координировать общий транспорт для LLM/History (derive history snapshot из LLM selection, делиться connectionId и lifecycle).
- [ ] **Транспорт/сессии out of registry.** Вынести логику старт/стоп/phase из `CapabilitySessionRegistry` в пайплайн, оставив в реестре только выдачу `withLlmSession`/lease и disconnect hooks.
- [ ] **Удаление зеркала.** После переезда всех зависимостей отказаться от зеркалирования состояния в `CapabilitySessionStateRegistry` и убрать/упростить `CapabilitySessionsClient`.
- [ ] **CapabilityPipelineFeature тесты.** После удаления зеркала вернуть файлы тестов и покрыть сценарии (A→∅→B смена selection, ошибки стартов, отмены, защита от устаревших событий).
- [ ] **Документировать ответственность.** Обновить `docs/architecture/setup.md` и `docs/codestyle.md`, добавив правило: SelectionFeature даёт только выбор, CapabilityPipelineFeature — единственный источник transport/session state. Клиенты запрещено подвязывать напрямую к CapabilitySessionRegistry/transportам.

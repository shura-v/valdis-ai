## Capability global state pipeline

### Context
Мы уходим от локальных стейтов внутри транспортов и сессий. Вместо них мы держим один глобальный конвейер per capability: `Selection → Transport → Session`. Каждая стадия описывается собственным состоянием, доступным из UI и из оркестратора.

### Слои состояния
1. **CapabilitySelectionState** — канонический выбор пользователя (устройство, режим, дополнительные параметры). Этот слой триггерит остальной конвейер.
2. **CapabilityTransportState** — handshake и жизненный цикл транспорта. Хранится снаружи транспорта; сам транспорт репортит обновления в оркестр.
3. **CapabilitySessionState** — производное состояние, вычисляемое поверх `TransportState`. Если handshake полностью покрывает потребности, слой можно схлопнуть до простого `SessionViewModel`, который лишь транслирует `TransportState` в UI.

Все состояния лежат в `CapabilityPipelineState` и индексируются по capability id (`[CapabilityID: PipelineState]`). Хранилище — единый стор/актор, так что все вьюхи могут читать/подписываться через TCA без прямых ссылок на транспорт.

### Оркестратор (CapabilityPipelineCoordinator)
* реализован как reducer, который получает действия (`Selection`, `Transport`, `Session`) и запускает/отменяет эффекты; сам код эффектов (start/stop транспорта) вынесен в dependency/клиенты;
* принимает события (`selectionChanged`, `transportEvent`, `sessionCommand`) и синхронно обновляет стор состояния;
* гарантирует, что изменение selection:
  * фиксируется в `CapabilitySelectionState`,
  * отправляет `stop()` текущему транспорту, переводя `TransportState` в `.stopping/.idle`,
  * после подтверждения запускает новый транспорт с контекстом selection и переводит его в `.connecting → .ready`;
* хранит минимальную бизнес-логику, акторизован (`actor`) и работает только с `Sendable` значениями;
* не позволяет транспортам держать приватный долгоживущий стейт — они лишь исполняют команды и репортят события назад через `@Sendable` callbacks.

### Поток событий
1. UI вызывает `selectionChanged(capabilityID, newSelection)` через TCA action.
2. Координатор обновляет selection, останавливает текущий транспорт и ждет `transportDidStop`.
3. После остановки создает/конфигурирует новый транспорт, передает ему `newSelection`.
4. Транспорт выполняет handshake и при каждом переходе (`connecting`, `ready`, `error`) уведомляет координатор.
5. Координатор обновляет `CapabilityTransportState` и, при необходимости, пересчитывает `CapabilitySessionState`.
6. UI получает новое состояние напрямую из стора без подписок на сами транспорты/сессии.

### UI интеграция
* Каждая SwiftUI вью скопит стор до конкретного `CapabilityPipelineState`.
* Любые кнопки/интеракции шлют действия в координатор на main actor.
* Никаких `WithViewStore`/`SwitchStore`: используем `@ObservableState` + стандартный SwiftUI control flow, хранение стора — на вью.

### Следующие шаги
1. Прототип `CapabilityPipelineCoordinator` (актор + TCA reducer).
2. Переезд существующих capability на новый стор (selection сначала, затем транспорт).
3. Удаление приватных полей state из транспортов/сессий после миграции.

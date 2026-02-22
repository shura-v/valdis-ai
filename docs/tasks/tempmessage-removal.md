# TempMessage removal

Статус: активный план.

## Scope and intent

- Удалить `TempMessage` как отдельный слой хранения и промоушена.
- Перейти на единый durable-поток сообщений + cursor/state в `HistorySyncState`.
- Для replay после reconnect использовать правило: resend всё после `lastSync`.
- UX состояния отправки решать через sync state/cursor механизм, без отдельной temp-сущности.
- Выполнить удаление в рамках V3 migration единым шагом (без промежуточных версий), включая message-path.

## Invariants

- Источник истины по истории: только durable `Message`.
- Replay: только через cursor (`lastSyncAt` + `lastMessageId`) и resend диапазона после cursor.
- Никакого `TempMessage -> Message` promotion пути.
- Подтверждение отправки: только server ack с последующим обновлением `HistorySyncState` (cursor advancement), без отдельного promotion-механизма.
- Никаких silent fallback/noop веток для отправки/синка.
- Переход `TempMessage -> Message` закрываем сразу в V3, без отдельной дополнительной версии.
- `StorageTempHistoryClient` удаляется полностью; после миграции не допускается его использование ни в runtime, ни в tests.

## Non-goals

- Не добавляем новую “временную” сущность взамен `TempMessage`.
- Не вводим второй параллельный pipeline для pending сообщений.
- Не делаем широких refactor вне сообщений/sync/UX-статуса отправки.

## Plan

### 1. Contract and architecture

- [x] Зафиксировать в `docs/architecture/history.md` удаление temp-layer и новый resend контракт.
- [x] Зафиксировать, как UI получает статус “в процессе/подтверждено” через `HistorySyncState`.
- [x] Зафиксировать совместимость с edit/delete сценарием при stale cursor.

### 2. Storage and domain cleanup

- [x] Удалить модель `TempMessage` и связанные snapshot/конвертеры.
- [x] Удалить репозиторий `TempMessageRepo` и полностью удалить `StorageTempHistoryClient` из runtime/tests и DI.
- [x] Обновить схему/композицию storage без temp таблицы через V3 migration.

### 3. Conversations/History pipeline migration

- [x] Переписать submit path (`ServerBackedMessageFacet`) на durable-only поток без `create temp`.
- [x] Удалить promotion шаги в `HistoryClientActor+Sync` и связанных фасетах.
- [x] Зафиксировать/реализовать, что ack-путь после submit продвигает только `HistorySyncState` (без temp promotion side-effects).
- [x] Убедиться, что resend после reconnect опирается только на cursor-дифф.
- [x] Обновить message-path в рамках V3 migration, чтобы не оставлять legacy temp-hooks.

### 4. UX status via sync state

- [x] Добавить/обновить статус отправки в UI через данные `HistorySyncState` (без temp сущностей). (UI now differentiates `Sending…` vs `Syncing…`.)
- [x] Зафиксировать поведение при reconnect/offline: статус восстанавливается из cursor/state. (Closed by decision: rely on runtime state machine; no extra cursor-derived UI status logic.)

### 5. Tests and acceptance

- [x] Обновить тесты, где ожидался `TempMessage` lifecycle.
- [x] Добавить регрессионный кейс: stale cursor + edit в начале истории + soft-delete хвоста.
- [x] Добавить регрессионный кейс: reconnect resend “всё после `lastSync`”.
- [x] Подтвердить, что history sync request/response работает без temp promotion.

## Acceptance

- Не осталось ни одного `read/write` к `TempMessage` ни в runtime, ни в tests.
- Нет кода `TempMessage` и promotion path в runtime.
- `StorageTempHistoryClient` отсутствует в кодовой базе (runtime/tests/DI).
- История синхронизируется только durable сообщениями.
- Replay после reconnect работает через cursor без temp буфера.
- UI показывает статус отправки через sync state механизм.

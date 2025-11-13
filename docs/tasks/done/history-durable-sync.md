# History Durable Sync Extraction

## Outcome
- HistoryClient формирует двойной поток: durable history внутри sync, temp-сообщения — только через командный канал.
- Повторная отправка темпов запускается после успешного `history.syncConversation`, используя актуальные `model/params` из selection.
- Документация обновлена, контракт зафиксирован в `docs/architecture/history.md` и `docs/tasks/done/history-migration.md`.

## Final Contract

### HistorySyncRequest
- Формируется только из устойчивых записей, новее `HistoryState.lastSyncAt`.
- Поля `messages` и `cursor` не содержат `TempMessage`; при отсутствии диффа запрос уходит с пустым списком.
- Повторный sync после смены провайдера/`baseURL` выполняется как полный.

### HistorySyncResponse
- Ответ содержит только подтверждённые durable-сообщения и новый курсор.
- Upsert производится батчем с проверкой `incoming.updatedAt` > `stored.updatedAt`.
- После применения курсор сохраняется через `historyState.saveCursor(response.cursor)` без модификации темпов.

### Temp delivery
- `flushEffect` запускается по завершении `history.syncConversation`: пока `historyPhase == .syncing` сообщения накапливаются в temp, а после получения статуса `.success`/`.skipped` выполняется один цикл `conversation.items.create` → `response.create`.
- При сетевой ошибке temp записи остаются pending и попадут в следующую попытку.
- Live-события `conversation.item.*` промоутят temp в durable и выполняют хард delete.

## Checklist
- [x] Развести durable-синхронизацию и командный канал (HistoryClient ↔ ServerBackedMessageFacet).
- [x] Гарантировать, что HistorySync работает только с устойчивыми сообщениями (`updatedAt` как арбитр).
- [x] Настроить повторную отправку темпов строго после успешного history-sync.
- [x] Обновить тесты для diff без повторной отправки; добавить сценарий реплея темпов.
- [x] Переписать документацию: раздел `History Sync` в `docs/architecture/history.md`, changelog, связанный план миграции.

## Dependencies
- Нужны существующие `HistorySyncStateClient` и актуальный storage API.
- Автофлеш темпов синхронизируется с миграцией HistoryPipeline; координация ведётся через общий план (`docs/tasks/done/migration.md`).

## Validation
- Интеграционный сценарий: новая база → history-sync подтягивает durable, temp уходят отдельно и получают ack.
- Смена endpoint сбрасывает курсор; первый sync делает полную загрузку, temp переотправляются после ответа.

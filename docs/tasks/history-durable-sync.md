# History Durable Sync Extraction

## Context
- История и командный канал сейчас пересекаются: `HistorySyncRequestDispatcher` сериализует `TempMessage` в `MessageSnapshot` и шлёт их вместе с HistorySyncRequest.
- После `HistorySyncResponse` клиент сразу досылает temp-сообщения, что смешивает "примирение" истории и применение действий.
- Из-за этого спецификация (`docs/new.md`) запутывает, а поведение не гарантирует корректный порядок при восстановлении беседы.

## Goals
1. Развести durable-синхронизацию и отправку темпов по разным каналам.
2. Гарантировать, что history sync работает только с устойчивыми сообщениями, опираясь на `updatedAt`.
3. Досылать temp-сообщения строго после успешного history-sync через `conversation.items.create`.
4. Обновить документацию и тесты, чтобы отражать новый порядок.

## Tasks
1. **HistorySyncRequest только с durable-диффом**
   - Извлечь из storage только устойчивые сообщения новее `HistoryState.lastSyncAt`.
   - Удалить конвертацию `TempMessageSnapshot → MessageSnapshot` в `HistorySyncRequestDispatcher`.
   - Убедиться, что HistorySyncRequest формируется даже при пустом диффе (содержит `conversation`, `cursor`).

2. **HistorySyncResponse без темпов**
   - Оставить обработку ответа: upsert durable, сохранить курсор, сбросить флаги.
   - Удалить код, который в рамках history-sync шлёт temp-сообщения или очищает temp-store.

3. **Темпы через командный канал**
   - После успешного history-sync инициировать отправку `conversation.items.create` для всех pendings.
   - Если отправка команд провалилась, оставить temp в pending и залогировать.
   - Гарантировать, что темпы не уходят до завершения history-sync.

4. **Тестирование**
   - Обновить unit/integration тесты history/barrier так, чтобы покрыть новый порядок (sync → flush temp).
   - Добавить тест на восстановление беседы: история приходит раньше, затем temp повторно отправляются.

5. **Документы**
   - Переписать раздел `History Sync` в `docs/new.md`, отделив историю и temp-команды.
   - Обновить changelog после выполнения.

## Dependencies
- Требует существующего `HistorySyncStateClient` и текущего storage API.
- Автофлеш темпов может зависеть от миграции HistoryPipeline — координировать с основным планом истории.

## Validation
- Пройти интеграционный сценарий: новая база + history-sync → durable подтягиваются, temp уходят отдельно и получают ack.
- Проверить смену endpoint: курсор сброшен, история чистится, temp переотправляются только после первого ответа.

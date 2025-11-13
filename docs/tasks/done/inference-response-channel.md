# Inference Response Channel Split

## Context
- Сейчас `conversation.items.create` служит и командой, и каналом получения ответа: сервер возвращает live-события, которые промоутят temp-записи.
- Планируется ввести отдельный `response.create`, чтобы разгрузить `conversation.items.create` и зафиксировать однонаправленный синк сообщений.
- Обновление должно сохранить совместимость с существующим temp-пайплайном и HistoryClient: sync остаётся только про durable истории.

## Goals
1. Разделить команду и ответ: `conversation.items.create` → «отправка промпта», `response.create` → «пришёл ответ ассистента».
2. Сохранить temp-модель: `TempConversation` и `TempMessage` промоутятся по `response.create`, а `conversation.items.create` остаётся однонаправленным (write-only) и больше не несёт параметров инференса.
3. Обновить ServerBackedMessageFacet и локальную оркестрацию так, чтобы они ожидали `response.create` перед промоушеном сообщений.
4. Согласовать контракт с HistoryClient: history-sync остаётся на durable событиях, `response.create` не влияет на курсор напрямую.
5. Обновить документацию/тесты, зафиксировать новый порядок и запретить ответы через `conversation.items.create`.

## Tasks
### Design & API
- [x] Специфицировать payload `response.create`: использовать поля (`conversation_id`, `reply_to`, `response_id`, `model`, `params`, `request_id`); `reply_to` указывает на id последнего пользовательского сообщения, `response_id` генерируется на клиенте (для возможности отмены, отмену делаем не в этой задаче).
- [x] Обновить payload `conversation.items.create`: убрать model и params, остальное оставить как есть.
- [x] Обновить контракт realtime/HTTP: `response.create` использует `request_id` для корреляции, без дополнительных ack-потоков.
- [x] Обновить `docs/architecture/inference.md` и связанные схемы, описывая двуступенчатую отправку (`conversation.items.create` → `response.create`).

### Client Implementation
- [x] Переписать `ServerBackedMessageFacet`: после `conversation.items.create` (без `model/params`, с `message_id`) сразу отправлять `response.create` (с `response_id`) и ожидать стандартные live-эвенты `conversation.item.*` для промоушена temp.

### Server Implementation
- [x] Добавить обработку `response.create` и маршрутизацию к inference рантайму.
- [x] Убедиться, что сервер продолжает подтверждать temp-сущности через стандартные `conversation.item.*` события после durable-записи (независимо от `response.create`) и что данные инференса туда не подмешиваются.
- [x] Разгрузить `conversation.items.create`: запретить серверу присылать ответ в том же канале (де-факто сделать его write-only).

### Testing & Rollout
- [x] Обновить интеграционные тесты (клиент ↔ сервер) под новый порядок вызовов, включая ретраи.
- [x] Обновить мониторинг/логирование, чтобы отслеживать `response.create` и его таймауты.

## Dependencies
- Требуется актуальный temp-пайплайн (`docs/tasks/done/history-durable-sync.md`).
- Плотное взаимодействие со Stage D (Inference layer) и активными работами по server runtime.

## Rollout Notes
- Переход выполняется без временных режимов и feature-флагов: сервер и клиент одновременно переключаются на `response.create`.
- Дополнительный бридж в HistoryClient не требуется — сервер записывает сообщения в durable storage и продолжает слать стандартные live-эвенты `conversation.item.*`.

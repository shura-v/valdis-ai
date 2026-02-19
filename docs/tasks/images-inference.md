# Images inference

Статус: активный план (отдельно от intake/preview задачи).

## Scope and intent

- Этот файл фиксирует отдельный план для image inference + server-backed parity + iOS↔macOS file sync.
- Текущий `docs/tasks/images.md` остаётся источником правды по intake/preview/lifecycle.
- В этом файле описан и подготовительный UI-шаг (Phase 0), и дальнейший inference/sync контракт.
- Транспортный инвариант для этой задачи: realtime события остаются в WebSocket (`/api/v1/realtime`), передача image binary для inference идёт через отдельные Vapor REST routes (`/api/v1/...`), без binary payload в WS.

## Execution order (incremental)

- Перед реализацией attachments sync/inference выполняем `docs/tasks/tempmessage-removal.md` (V3 migration), чтобы убрать temp-layer и упростить message/sync поток.
- Сначала закрываем local image inference path (Phase 1 + Phase 2) как отдельный минимальный инкремент.
- После этого подключаем server-backed parity и iOS↔macOS sync (Phase 3 + Phase 4) на REST upload контракте.

## Phase 0 — Message UI strip (no inference wiring)

- [x] В `Message` показывать все image attachments после submit (без лимита/агрегации `+X`).
- [x] Layout: wrap по ширине bubble, без horizontal scroll.
- [x] Зафиксировать стабильный размер preview, чтобы избежать layout-jump при скролле.
- [x] Использовать текущий thumbnail pipeline; inference payload не менять.
- [x] Проверить perf скролла на длинной ленте с большим числом image previews.

## Phase 7 decomposition

### Agreed incremental contract (direct path vs sync)

- Attachment-first terminology: используем `Attachment`/`attachmentId` во всех слоях; image — это частный `Attachment.kind`.
- Attachment sync authority: хозяин статуса — клиент. Решение о “успешно синкнуто / не синкнуто” принимается только по факту `ack`.
- Direct inference path не ждёт полного sync backlog: в payload идут только `attachment_ids`, для которых binary уже доступен на Mac к моменту submit.
- iOS↔macOS attachment sync остаётся `non-critical path` для текущего assistant response и выполняется в фоне.
- Очерёдность sync фиксируем как newest-first: синкаем attachments с конца истории conversation к началу.
- Порядок sync фиксируем как attachments-first: сначала синкаем attachments, и только после этого синкаем сообщения.
- Edit gate жёсткий на уровне conversation: пока есть хотя бы один `not_synced` attachment в conversation, редактирование любых сообщений этой conversation запрещено.
- Разблокировка edit происходит только после успешного завершения sync всех attachments conversation (без fallback).
- Selection policy для inference: user-tail only, stop на первом non-user, max 10 attachments, overflow -> alert + deterministic trim.
- Owner для порядка attachments: `Message` или `TempMessage`; порядок всегда берётся из `attachmentIDs` owner-сообщения.

### Agreed attachment payload resolution contract

- `LlmCapability` остаётся тонкой: передаёт в resolver только `attachmentIds`.
- В capability constructor инжектим payload-aware реестр резолверов (по `Attachment.kind`), а не файловую логику.
- Resolver сам делает lookup `Attachment` по id, читает binary и возвращает provider payload parts в нужном wire-формате.
- Внешний контракт inference payload не содержит binary/base64; binary живёт внутри resolver/capability pipeline на Mac.
- Если `Attachment.kind` не поддержан выбранной capability, auto-fallback запрещён:
  - до старта inference показываем user confirm (`Cancel/Continue`) с перечислением исключаемых attachments;
  - `Continue` -> продолжаем без неподдерживаемых attachments;
  - `Cancel` -> отменяем submit без побочных эффектов.
- Для missing attachment по `attachmentId` возвращаем controlled `AppError`; без silent skip.

### 1. Image inference contract (spec first)

- [x] Зафиксировать источник бинаря для inference (`Attachment` file path / remote reference) без silent fallback.
- [x] Зафиксировать единый формат image-part в inference payload (local/server-backed).
- [x] Зафиксировать policy выбора image context: user-tail only, stop на первом non-user, max 10 attachments, overflow -> alert + deterministic trim.
- [x] Зафиксировать порядок изображений: стабильный и основанный на `attachmentIDs` owner-сообщения (`Message` или `TempMessage`).

### 2. Local image inference path

- [ ] Реализовать сбор image context из message history по policy.
- [ ] Реализовать `Attachment -> file URL/bytes` резолв без implicit cache short-circuit.
- [ ] Реализовать маппинг image-part в provider requests для local inference.
- [ ] Добавить `AppError`-ошибки для missing/corrupt/unreadable image input.
- [ ] Добавить structured logging для image inference path.

### 3. Server-backed parity

- [x] Зафиксировать transport-контракт: WS остаётся для realtime событий, image payload между iOS и Mac передаётся через REST upload endpoint.
- [ ] Реализовать ingest image payload на Mac с привязкой к тем же `Attachment` сущностям.
- [ ] Обеспечить одинаковое построение image context для local и server-backed (единый контракт/ожидания).
- [x] Подтвердить parity promotion (`TempMessage -> Message`) без потери `attachmentIds` и image references.

Черновик transport-контракта (server-backed):
- REST upload endpoint: `POST /api/v1/attachments/upload` (Vapor HTTP route, вне `/api/v1/realtime`).
- Upload mode: только single-item upload (один attachment за запрос), batch upload не используем.
- Request: `multipart/form-data` с полями `attachment_id` (UUID), `file` (binary).
- Response (`200`): `attachment_id`; это единственный `ack` успешной durable записи.
- Realtime submit/inference event в WS передаёт только `attachment_ids` (без binary); Mac перед вызовом capability резолвит IDs через payload resolver.
- Техническая проверка на сервере в inference-path: attachment по `attachment_id` должен существовать; иначе controlled `AppError` (без silent fallback).

### 4. iOS <-> macOS file sync

- [x] Зафиксировать протокол (`id/kind + binary`) и требования к ack-driven sync.
- [x] Зафиксировать retry-модель: если `ack` не получен, клиент отправляет attachment повторно с тем же `attachment_id`.
- [x] Зафиксировать server write policy: при повторной отправке по тому же `attachment_id` Mac перезаписывает attachment (клиент — источник истины).
- [ ] Зафиксировать cleanup policy для недозагруженных файлов только по lifecycle-событиям.

Протокол и ошибки (детализация для реализации):
- Валидация upload: бизнес-валидации размеров/формата делает клиент; сервер в sync-path принимает binary под клиентским `attachment_id`.
- Однозначная модель статуса: есть `ack` -> sync успешен; нет `ack` -> sync неуспешен.
- `ack` в этом контракте: HTTP `200` + `attachment_id` в ответе upload.
- При отсутствии `ack` клиент отправляет attachment повторно; отдельного recovery-механизма/форса нет.
- На повторном upload с тем же `attachment_id` Mac выполняет перезапись бинаря по этому id.
- Ошибки upload/sync только технические (I/O/transport); бизнес-лимиты на стороне сервера не вводим.
- Все ошибки маппим в `AppError` nested codes; `details` только для диагностики.
- Partial transfer: пишем во временный файл, перенос в целевое хранилище только после успешной полной записи.
- Cleanup policy: недозагруженные/невалидные временные файлы удаляем только по lifecycle-событиям sync-пайплайна (без фонового silent sweep).

Permanent invariants (никогда не реализуем):
- Никогда не добавляем отдельный fail-path orchestration/branching для `partialTransfer` и похожих кейсов.
- Никогда не добавляем “умные” retry/dedupe/repair очереди поверх текущего порядка sync.
- Никогда не добавляем серверные бизнес-валидации attachment размеров/форматов (это ответственность клиента).
- Никогда не добавляем silent fallback/noop при ошибках sync/inference attachment-пайплайна.

### 5. Overlap send + intake integration

- [ ] Покрыть сценарий: send во время intake, затем intake completion.
- [ ] Покрыть сценарий: send во время intake, затем intake failure.
- [ ] Покрыть сценарий: несколько `SendWorkItem` + rebound intake jobs.
- [ ] Проверить, что overlap не ломает draft/edit invariants и порядок attachments.

### 6. Tests and acceptance

- [ ] Unit tests: context selection policy (tail-only/stop/limit/order).
- [ ] Unit tests: local image payload assembly.
- [ ] Unit tests: server-backed payload assembly + promotion parity.
- [ ] Integration tests: iOS->Mac transfer + inference submit e2e.
- [ ] Regression tests: no auto-delete on fail-path, deterministic alert behavior, no hidden fallback.

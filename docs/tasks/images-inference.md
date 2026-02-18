# Images inference

Статус: активный план (отдельно от intake/preview задачи).

## Scope and intent

- Этот файл фиксирует отдельный план для image inference + server-backed parity + iOS↔macOS file sync.
- Текущий `docs/tasks/images.md` остаётся источником правды по intake/preview/lifecycle.
- В этом файле описан и подготовительный UI-шаг (Phase 0), и дальнейший inference/sync контракт.
- Транспортный инвариант для этой задачи: realtime события остаются в WebSocket (`/api/v1/realtime`), передача image binary для inference идёт через отдельные Vapor REST routes (`/api/v1/...`), без binary payload в WS.

## Execution order (incremental)

- Сначала закрываем local image inference path (Phase 1 + Phase 2) как отдельный минимальный инкремент.
- После этого подключаем server-backed parity и iOS↔macOS sync (Phase 3 + Phase 4) на REST upload контракте.

## Phase 0 — Message UI strip (no inference wiring)

- [x] В `Message` показывать все image attachments после submit (без лимита/агрегации `+X`).
- [x] Layout: wrap по ширине bubble, без horizontal scroll.
- [x] Зафиксировать стабильный размер preview, чтобы избежать layout-jump при скролле.
- [x] Использовать текущий thumbnail pipeline; inference payload не менять.
- [x] Проверить perf скролла на длинной ленте с большим числом image previews.

## Phase 7 decomposition

### 1. Image inference contract (spec first)

- [ ] Зафиксировать источник бинаря для inference (`Attachment` file path / remote reference) без silent fallback.
- [ ] Зафиксировать единый формат image-part в inference payload (local/server-backed).
- [ ] Зафиксировать policy выбора image context: user-tail only, stop на первом non-user, max 10 images, overflow -> alert + deterministic trim.
- [ ] Зафиксировать порядок изображений: стабильный и основанный на `attachmentIds` owner-сущности.

### 2. Local image inference path

- [ ] Реализовать сбор image context из message history по policy.
- [ ] Реализовать `Attachment -> file URL/bytes` резолв без implicit cache short-circuit.
- [ ] Реализовать маппинг image-part в provider requests для local inference.
- [ ] Добавить `AppError`-ошибки для missing/corrupt/unreadable image input.
- [ ] Добавить structured logging для image inference path.

### 3. Server-backed parity

- [ ] Зафиксировать transport-контракт: WS остаётся для realtime событий, image payload между iOS и Mac передаётся через REST upload endpoint.
- [ ] Реализовать ingest image payload на Mac с привязкой к тем же `Attachment` сущностям.
- [ ] Обеспечить одинаковое построение image context для local и server-backed (единый контракт/ожидания).
- [ ] Подтвердить parity promotion (`TempMessage -> Message`) без потери `attachmentIds` и image references.

Черновик transport-контракта (server-backed):
- REST upload endpoint: `POST /api/v1/attachments/upload` (Vapor HTTP route, вне `/api/v1/realtime`).
- Request: `multipart/form-data` с полями `attachment_id` (UUID), `sha256` (hex), `size` (bytes), `mime`, `file` (binary).
- Response (`200`): `attachment_id`, `sha256`, `size`, `mime`, `status` (`stored` | `already_present`).
- Идемпотентность: ключ `(attachment_id, sha256)`. Повтор с тем же ключом возвращает `already_present`, без дублирования записи.
- Конфликт: если `attachment_id` уже существует с другим `sha256` или `mime`, вернуть controlled error (без автоперезаписи).
- Realtime submit/inference event в WS передаёт только `attachment_ids` (без binary); Mac перед инференсом резолвит IDs в локальные файлы.
- Если для `attachment_id` binary не загружен/повреждён, inference завершается controlled `AppError` (без silent fallback).

### 4. iOS <-> macOS file sync

- [ ] Зафиксировать протокол (`id/hash/size/mime + binary`) и требования к идемпотентности.
- [ ] Реализовать идемпотентную запись на стороне Mac без дублирования артефактов.
- [ ] Обработать partial/failed transfer с controlled error (без silent skip).
- [ ] Зафиксировать cleanup policy для недозагруженных файлов только по lifecycle-событиям.

Протокол и ошибки (детализация для реализации):
- Валидация upload: `size` из metadata должен совпадать с фактическим размером бинаря; `sha256` должен совпадать с вычисленным хэшем.
- Ошибки upload: `payloadTooLarge`, `invalidMime`, `sizeMismatch`, `hashMismatch`, `partialTransfer`, `attachmentConflict`.
- Все ошибки маппим в `AppError` nested codes; `details` только для диагностики.
- Partial transfer: пишем во временный файл, перенос в целевое хранилище только после успешной полной валидации.
- Cleanup policy: недозагруженные/невалидные временные файлы удаляем только по lifecycle-событиям sync-пайплайна (без фонового silent sweep).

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

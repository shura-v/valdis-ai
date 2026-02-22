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

### Agreed incremental contract (sync-first)

- Attachment-first terminology: используем `Attachment`/`attachmentId` во всех слоях; image — это частный `Attachment.kind`.
- Attachment sync authority: хозяин статуса — клиент. Решение о “успешно синкнуто / не синкнуто” принимается только по факту `ack`.
- Текущий submit следует текущему runtime-порядку: `response.create` отправляем только после успешного sync аттачей + сообщений.
- Attachment sync встраивается в этот общий message-driven sync-поток и является обязательной фазой перед message sync в submit path.
- Очерёдность sync фиксируем как обычный порядок `asc` (стабильный детерминированный порядок).
- Порядок sync фиксируем как attachments-first: сначала синкаем attachments, и только после этого синкаем сообщения.
- Selection policy для inference: user-tail only, stop на первом non-user, max 10 attachments, overflow -> alert + deterministic trim.
- Owner для порядка attachments: `Message`; порядок всегда берётся из `attachmentIDs` owner-сообщения.

### Agreed attachment payload resolution contract

- `LlmCapability` остаётся тонкой по I/O: передаёт в resolver только `attachmentIds`.
- В capability constructor инжектим:
  - единый `AttachmentBinaryResolver` (только lookup/read bytes),
  - `AttachmentPayloadEncoders` (контейнер энкодеров для provider-ready payload parts).
- Resolver сам делает lookup `Attachment` по id, читает file URL/bytes и возвращает бинарные данные + метаданные (`kind`, `mimeType`) без provider-specific маппинга.
- Provider-specific mapping в wire-format (`base64/data-url/provider image part`, resize/compression policy для запроса) выполняется encoder-слоем, который вызывается capability.
- Provider format policy для image payload:
  - OpenAI-compatible / Anthropic: если исходный `mimeType` поддерживается провайдером, отправляем as-is; иначе делаем preprocessing и fallback в `image/jpeg`.
  - Ollama: всегда делаем preprocessing и отправляем `image/jpeg` (без as-is ветки).
  - Apple (текущий local path): attachments не отправляем.
- Preprocessing policy (inference payload only, не storage original):
  - decode + orientation normalize + `sRGB`;
  - resize до `1280px` по большей стороне (только downscale, без upscale);
  - controlled compression quality;
  - deterministic output MIME (`image/jpeg` в fallback path и всегда для Ollama).
- Provider/model-specific проверка support (`unsupported kind/model`) выполняется в capability-слое до/во время mapping в provider request.
- Источник model support: capability хранит `modelSupport` cache в своём actor-state.
  - cache обновляется в `listModels`;
  - `createResponse` использует cache для preflight решения по attachment support.
- В resolver-пайплайне запрещён implicit cache short-circuit: каждый inference request выполняет явный резолв по переданным `attachmentIds`.
- Внешний контракт inference payload не содержит binary/base64; binary живёт внутри resolver/capability pipeline на Mac.
- Unsupported flow (strict-only, без auto-fallback) выносится в отдельную фазу `4.5` ниже.
- До закрытия `Phase 4.5` все attachments в inference трактуем как `supported` (без preflight reject по unsupported kind/model).
- Для missing attachment по `attachmentId` возвращаем controlled `AppError`; без silent skip.

### 1. Image inference contract (spec first)

- [x] Зафиксировать источник бинаря для inference (`Attachment` file path / remote reference) без silent fallback.
- [x] Зафиксировать единый формат image-part в inference payload (local/server-backed).
- [x] Зафиксировать policy выбора image context: user-tail only, stop на первом non-user, max 10 attachments, overflow -> alert + deterministic trim.
- [x] Зафиксировать порядок изображений: стабильный и основанный на `attachmentIDs` owner-сообщения (`Message`).
- [x] Зафиксировать DI-контракт `AttachmentBinaryResolver + AttachmentPayloadEncoders` для `LlmCapability` constructors.
- [x] Зафиксировать policy model-support cache в capability (`listModels` -> cache, `createResponse` -> read).

### 2. Local image inference path

- [x] Реализовать сбор image context из message history по policy.
- [x] Внедрить `AttachmentBinaryResolver` в constructors локальных `LlmCapability`.
- [x] Внедрить `AttachmentPayloadEncoders` в constructors локальных `LlmCapability` (image encoder как первый энкодер в контейнере).
- [x] Добавить/подключить model-support cache в локальных capability (`listModels` update, `createResponse` read).
- [x] Реализовать `Attachment -> file URL/bytes` резолв без implicit cache short-circuit.
- [x] Реализовать маппинг image-part в provider requests для local inference.
- [x] Реализовать provider format policy: as-is для supported MIME (OpenAI-compatible/Anthropic), fallback в JPEG; для Ollama always-JPEG preprocessing.
- [x] Добавить обновление LLM model modalities без реконнекта: вызывать post-connect refresh на model selection apply и складывать модальности в inventory (LLM-only enum).
- [x] OpenAI-compatible modalities policy: не хардкодить support; default = `unknown`, provider-specific enrich (первым шагом OpenRouter), остальные openai-compatible остаются `unknown` до отдельного reliable source/probe.
- [x] Добавить `AppError`-ошибки для missing/corrupt/unreadable image input.
- [x] Добавить structured logging для image inference path.

### 3. Server-backed parity

- [x] Зафиксировать transport-контракт: WS остаётся для realtime событий, image payload между iOS и Mac передаётся через REST upload endpoint.
- [x] Переиспользовать существующий message/history sync cursor как единственный источник позиции для attachments sync (без отдельного `attachment_sync_cursor`).
- [x] Реализовать двусторонний attachments preflight endpoint: клиент отправляет `conversation_id`, текущий history `cursor` и candidate `attachment_ids` из submit snapshot/текущего message-среза; сервер отвечает diff-срезом `upload_attachment_ids` + `download_attachment_ids`.
- [x] Реализовать ingest image payload на Mac с привязкой к тем же `Attachment` сущностям: upload по `attachment_id`, durable write/upsert, idempotent overwrite на retry, ack-driven flow.
- [ ] Реализовать обратный канал `Mac -> iPhone` для attachment payload (download/rehydration по `attachment_id`), чтобы клиент мог восстановить локальный бинарь.
- [ ] Реализовать orchestration транзакции `iPhone <-> Mac` с жёсткой очередностью:
  `submit snapshot -> preflight diff -> upload missing -> download missing -> history/messages sync -> response.create`.
- [ ] Зафиксировать и реализовать gating: любой fail на шагах `preflight/upload/download/history` блокирует `response.create`; без auto-fallback/auto-ignore.
- [ ] Зафиксировать и реализовать trigger policy:
  upload `iPhone -> Mac` запускается только из submit/sync-транзакции (не из `conversation.item.added`);
  `conversation.item.added` используется только для hydration-check (если бинарь уже есть локально -> noop, иначе `Mac -> iPhone` rehydration).
- [ ] Обеспечить одинаковое построение image context для local и server-backed (единый контракт/ожидания).
- [ ] Реализовать ingest `AppError` на WS-клиенте из `ErrorEvent` (`message + details`), включая восстановление typed-кода из `app_error_code` и сохранение machine-readable `details`.
- [x] Подтвердить, что после V3 migration (`tempmessage-removal`) submit/sync поток остаётся durable-only и не теряет `attachmentIds`/image references.

### 4.5. Unsupported attachments strict flow

- [ ] Реализовать preflight в capability: при unsupported attachment kind/model бросаем typed `AppError` и не стартуем inference.
- [ ] Зафиксировать machine-readable `details` ошибки: `unsupported_attachment_ids`, `unsupported_kinds`, `model_id`, `provider_kind`.
- [ ] Для server-backed path прокидывать ту же ошибку по WS инициатору inference (iPhone), без потери `details`.
- [ ] UI flow для ошибки unsupported:
  - [ ] `Cancel`: завершить flow без повторного submit.
  - [ ] `Continue`/`Force ignore unsupported`: явный user confirm и новый submit с отфильтрованными `attachmentIds`.
  - [ ] Никаких auto-fallback/auto-ignore; только explicit action пользователя.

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
- [x] Зафиксировать cleanup policy для недозагруженных файлов только по lifecycle-событиям.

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
  Lifecycle events для cleanup (и только они):
  - `upload_succeeded(attachment_id)`: удалить временный файл attempt-а после атомарного promote в durable path.
  - `upload_failed(attachment_id)`: удалить временный файл failed attempt-а; attachment остаётся `not_synced` для retry.
  - `run_cancelled(conversation_id)`: удалить все временные файлы активного run для этой conversation.
  - `queue_dropped(conversation_id)` (например, после `ConversationDeleted`): удалить все временные файлы контекста очереди.
  - `app_start_recovery`: удалить временные файлы незавершённых attempt-ов, оставшиеся после аварийного завершения процесса.
  - Вне этих событий cleanup не выполняем: нет фонового sweeper, нет cleanup по таймеру, нет cleanup на read-path.

Queue orchestration contract (per conversation):
- Sync-очередь выносим в отдельный компонент (например, `AttachmentSyncQueue`) вне capability; capability только прокидывает intents/events.
- Один активный worker на conversation (`single-writer`), параллельные прогоны запрещены.
- UI не блокируем: новые user intents во время sync складываются в `pendingIntents`.
- `new user intent` в этом контракте — только:
  - новый `submit` (text или audio);
  - `submit edit`.
- Intake/picker/preview и прочие UI-события не считаются user intent для restart/retry sync.
- На старте run фиксируем immutable `activeSnapshot`; дальнейшие intents в него не домешиваются.
- После завершения активного run делаем compaction следующего snapshot:
  - dedupe по `attachment_id`;
  - drop `softDeleted`;
  - drop `acked`;
  - затем запускаем следующий run, если список не пуст.
- Queue blocking rule: `stop-the-line`.
  - Ошибка одного upload блокирует дальнейшее продвижение очереди текущей conversation.
  - UI показывает CTA `Sync failed, retry?`.
  - `Retry` и новый user intent эквивалентны: оба запускают тот же restart blocked очереди.
  - Restart всегда начинается с failed-head (без skip), затем применяем compaction (`dedupe + drop softDeleted + drop acked`).
  - failed элементы остаются `not_synced`; retry идёт с тем же `attachment_id` (idempotent overwrite на сервере).
- Attachments не живут отдельным хвостом: это часть единого message-driven sync-плана.
  - План формируется от owner-сообщений (`Message`) в порядке `attachmentIDs`.
  - Очередь работает с attachments как с обязательной фазой этого общего плана, а не как с отдельным ad-hoc процессом.

Sync transaction + inference gate (server-backed):
- Sync-транзакцию для submit явно стартует клиент.
- Пока транзакция не завершена на Mac, inference не стартует.
- После завершения транзакции (`attachments + messages`) Mac запускает стандартный inference flow.
- Если во время транзакции на Mac добавились новые user-сообщения, это не отменяет submit и не приводит к silent ignore: после `sync complete` выполняем обычный flow на актуальном хвосте user-сообщений и их attachments.
- В рамках однопользовательского сценария не вводим дополнительные user-identity проверки; важен только порядок событий и завершение транзакции.
- UX-индикатор: пока на Mac активна server sync-транзакция, в верхнем toolbar слева показываем `circular ProgressView` на основном экране чата (detail/main surface), не в sidebar toolbar.

Lifecycle precedence over sync:
- `ConversationDeleted` для target conversation имеет высший приоритет:
  - немедленно отменяем `active` run;
  - очищаем `pendingIntents`;
  - полностью выходим из sync-контекста этой conversation (queue drop).
- `MessageDeleted` во время sync:
  - связанные attachments помечаем `softDeleted`;
  - исключаем их из следующего snapshot при compaction.
- Если `ack` пришёл после того, как attachment/message отмечен soft-deleted:
  - `ack` считаем технически валидным для завершения transport attempt;
  - attachment не возвращаем в pending/sync-план для этой conversation.

Permanent invariants (никогда не реализуем):
- Никогда не добавляем отдельный fail-path orchestration/branching для `partialTransfer` и похожих кейсов.
- Никогда не добавляем дополнительные retry/dedupe/repair механики поверх уже зафиксированного queue/compaction контракта этого документа.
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

# Images support

Статус: активная задача (основной источник по intake/lifecycle; связанные части вынесены в отдельные docs/tasks файлы).

## Scope and intent

- Этот файл покрывает intake/lifecycle/preview и общий images-контракт.
- Inference/server-backed parity описаны отдельно в `docs/tasks/done/images-inference.md`.
- Draft-focused контекст и миграционные заметки — в `docs/tasks/done/images-drafts.md`.
- Цель: единая, непротиворечивая модель вложений для draft/edit/send/promotion.

## Core decisions (фиксировано)

- `Attachment` — единственная persisted сущность файла/метаданных.
- В `Attachment` нет ownership-полей (`messageId`, `ownerKind` и т.п.).
- Ownership задаётся только списками `attachmentIds` в owner-сущностях.
- Никаких `DraftAttachment*` сущностей.
- Никаких auto-cleanup удалений на send/session/inference fail-path.

## Ownership model

- Draft/Edit state хранит:
- `attachments: [UUID]`
- `initialAttachments: [UUID]`
- `markedDeleted: Set<UUID>`

- `Message` хранит:
- `attachmentIds: [UUID]`

Переход owner-контекста выполняется только переносом id:
- `Draft -> Message`

## Lifecycle invariants

- `new draft`: `initialAttachments = []`.
- `edit existing`: `initialAttachments = attachmentIds` редактируемого сообщения.
- `finish` включает:
1. send нового draft
2. submit edit existing message

После `finish`:
- draft завершён
- никаких автоматических возвратов обратно в draft

## Deletion policy (strict)

В draft/edit режиме удаление в UI = mark-delete, без немедленного физического удаления.

Физическое удаление `Attachment` (DB + file) только в случаях:

1. `cancel` draft/edit:
- restore к `initialAttachments`
- удалить `(currentAttachments - initialAttachments)`

2. `finish` draft/edit:
- применить `markedDeleted` для текущей draft-сессии
- не удалять attachments, которые уходят в `Message`

3. удаление owner-сущности (`Message`):
- удалить её attachments

Запрещено:
- автоудаление attachments при fail-path отправки/сессии

## Intake model

- Intake сразу сохраняет файл на диск и создаёт persisted `Attachment`.
- Пока intake в процессе, пользователь видит item-level статус.
- Общий статус вычисляется из массива item-статусов (computed).
- Очередь отправки сохраняем; она особенно важна для server-backed overlap.

## Data/format constraints

- `Attachment` immutable по binary identity (`path/hash/size/mime/image metadata`) после создания.
- Порядок вложений хранится только в owner-структурах (`attachmentIds`).
- `mimeType` определяется по содержимому (`UTType`/magic), не по расширению.
- Для image применяем нормализацию (ориентация/размер/цветовое пространство) по pipeline ниже.

## Image processing policy

- Без tiling.
- Пропекать EXIF orientation в пиксели до дальнейшей обработки.
- Выходной color space: `sRGB`.
- Лимиты:
- `maxLongEdge = 2048`
- `maxMegapixels = 4`
- `maxAspectRatio = 8:1` (и обратный)
- Кодек:
- non-alpha: JPEG (~0.8)
- alpha: PNG
- Thumbnail:
- PNG `256x256`, `aspectFill + center crop`
- UI-показ `128x128`

## Inference image context policy

- Image recall не поддерживаем.
- Для нового inference отправляем только непрочитанный user-tail:
- идём с конца
- берём только user-сообщения
- стоп на первом `role != user`
- Если картинок больше 10, отправляем только последние 10 и показываем alert.

## Plan (checklist)

### Phase 0 — Baseline UI wiring

- [x] Composer action buttons (platform-aware).
- [x] Подключены `PhotosPicker` и `fileImporter`.
- [x] Для iOS добавлена камера.
- [x] Лимиты выбора (pre/post) для picker/importer.
- [x] Рефактор draft storage под `ComposerDraft`.

### Phase 1 — Draft attachment state and persistence

- [x] Единая persisted модель `Attachment` для intake.
- [x] Добавлены draft actions: add/remove/clear attachments.
- [x] Обновлены begin/cancel edit инварианты под attachments.
- [x] Обновлены тесты draft contract.
- [x] Intake completion привязан к initiating draft context.

### Phase 2 — Shared intake orchestration in ChatRoot

- [x] Intake orchestration вынесен в root child reducer.
- [x] Общий intake pipeline для composer + avatar surface.
- [x] Owner map per intake job живёт отдельно от draft UI state.
- [x] Start in draft -> send snapshot/rebind -> completion by bound owner.
- [x] Переключение conversation во время edit = intentional hard-exit edit context.

### Phase 3 — Ownership simplification (no attachment ownership)

- [x] Удалены ownership-поля из `Attachment`.
- [x] Удалены термины/сущности `DraftAttachment*`.
- [x] Ownership реализован только переносом `attachmentIds` между Draft/Temp/Message.
- [x] Убран runtime-path `TempConversation` (create/read/promote); durable `Conversation` остаётся источником истины.
- [x] Полностью удалить `TempConversation` из кода и тестов (включая promote/исторические runtime-path), оставить только durable `Conversation`.

### Phase 4 — Send queue and flush semantics

- [x] Queue работает как `SendWorkItem`-based flow (вместо single-slot cleanup).
- [x] Fail-path не удаляет attachments автоматически.

### Phase 5 — Draft/edit lifecycle hardening

- [x] Заменить `editingMessageId` на `editingMessage { conversationId, messageId }`, делать hard reset edit-состояния только при смене edit-target (а не при любом switch conversation), и добавить индикатор (pencil) в списке conversations для `editingMessage.conversationId`.
- [x] New draft cancel: delete all added.
- [x] Edit cancel: delete only `(current - initial)`.
- [x] Finish new/edit: корректный перенос ids + no-return-to-draft.
- [x] Проверить сценарии switch conversation во время edit/intake.
- [x] Text submit при `intake in-flight`: блокировать submit (`sendText`/`submitEdit`) до завершения intake; после завершения intake submit доступен без мутации/сброса активного draft state (в зависимости от кейса: new draft или edit draft).
- [x] STT autosubmit при `intake in-flight`: буферизовать autosubmit, сразу включать `audio.isSuppressed`, отправлять буфер только после завершения intake (исключить второй autosubmit в окне overlap).

### Phase 6 — Processing and preview UX

- [x] Довести normalizer/encoder pipeline до финального контракта (orientation/sRGB/limits).
- [x] Реализовать thumbnail strip UX: preview states.
- [x] Реализовать thumbnail strip UX: remove action/state.
- [x] Реализовать tap-to-preview: по клику на thumbnail открывать full image из `originalRelativePath` нативным способом (iOS/macOS).
- [x] Реализовать attachment error states через alert-level сообщения.
- [x] Обработать ошибки normalizer intake в UX через alert-level сообщения (без silent skip).
- [x] Проверить runtime memory policy preview (без raw bytes в draft state).

### Phase 7 — Inference and server-backed parity

- [x] См. `docs/tasks/done/images-inference.md` (отдельный план по inference, server-backed parity и sync).

### Phase 8 — Input extensions

- [x] Copy/Paste image/file.
- [x] Drag & Drop (macOS, при возможности iPad).
- [x] Единый ingestion pipeline для picker/paste/dnd.
- [x] Если модель явно не поддерживает аттачи, при `Drag & Drop` / `Copy/Paste` показывать поясняющий alert.

### Phase 9 — Final hardening

- [x] Полный `make test`.
- [x] Доп. тесты на cleanup/orphan scenarios (покрыто существующими тестами `ChatRootFeatureDraftSessionTests`).
- [x] Доп. тесты на deterministic item-status + computed overall (N/A в текущем контракте: `AttachmentRef.UIStatus` содержит только `.ready`).

## Acceptance criteria

- В `Attachment` нет ownership-полей уровня message/session (`messageId`, `ownerKind` и т.п.); `conversationId` допустим и используется как conversation-привязка.
- Единственный механизм смены owner-контекста: перенос `attachmentIds` между Draft/Message.
- Нет auto-cleanup на fail-path.
- Удаление файлов происходит только по lifecycle-событиям из этого документа, включая cleanup overflow при clamp intake.
- Task-source разделён по подпотокам: `docs/tasks/done/images.md` (intake/lifecycle), `docs/tasks/done/images-inference.md` (inference/server-backed parity), `docs/tasks/done/images-drafts.md` (draft-focused контекст).

# Images v2

Статус: активный план. Этот документ заменяет предыдущую схему в `docs/tasks/images.md`.

## Core decision

- Никакого ownership в `Attachment`.
- Никакого `messageId` в `Attachment`.
- Мы не перебинживаем attachment-записи.
- Мы только перекладываем `attachmentIds` между owner-сущностями:
- `DraftState` -> `TempMessage` -> `Message`.

## Data model

- `Attachment` — единственная persisted сущность файла/метаданных.
- `Attachment` не хранит owner-поля.
- `Attachment` immutable в части binary identity (path/hash/size/mime/image meta).
- Порядок вложений хранится только в owner-структурах (`attachmentIds: [UUID]`).

Owner-структуры:

- Draft/Edit state:
- `attachments: [UUID]`.
- `initialAttachments: [UUID]`.
- `markedDeleted: Set<UUID>` (draft-local intent).
- `TempMessage`:
- `attachments: [UUID]`.
- `Message`:
- `attachments: [UUID]`.

## Draft/Edit lifecycle

- `new draft`:
- `initialAttachments = []`.
- `edit existing`:
- `initialAttachments = message.attachments`.

`finish` включает:

1. send нового draft;
2. submit edit existing message.

После `finish`:

- draft закрыт,
- автоматических возвратов attachments обратно в draft нет.

## Deletion policy (strict)

В draft/edit режиме удаление в UI = mark-delete, без немедленного физического удаления.

Физическое удаление `Attachment` (DB + file) только в случаях:

1. `cancel` draft/edit:
- restore до `initialAttachments`;
- удалить `currentAttachments - initialAttachments`.

2. `finish` draft/edit:
- применить mark-delete для текущей draft-сессии;
- не удалять attachments, которые уходят в `TempMessage/Message`.

3. удаление `TempMessage/Message` owner:
- удалить attachments owner-а.

4. special case promotion:
- при `TempMessage -> Message` attachments не удаляются, только переносятся ids.

Запрещено:

- auto-delete на send/session/inference fail path.

## Intake model

- Intake сохраняет файл + создает `Attachment` сразу при add пользователя.
- Runtime статус только per-item в `AttachmentItem`:
- `processing`, `ready`, `failed`, `markedDeleted`.
- Общий статус only computed от массива `AttachmentItem`.
- `IntakeJob` допускается только как технический correlation id (если нужен для async callbacks).

## Queue

- Очередь (`SendWorkItem`) сохраняем.
- В queue храним `attachmentIds` в порядке draft.
- Queue особенно важна для server-backed overlap сценариев.

## Increment plan

### Increment 1 — Schema/state alignment (no ownership)

- [x] Удалить ownership-поля из `Attachment` (`messageId` и связанные маппинги/эффекты).
- [x] Зафиксировать `attachments + initialAttachments + markedDeleted` в draft/edit state.
- [x] Удалить оставшиеся термины/сущности `DraftAttachment*`.

### Increment 2 — Lifecycle rules

- [x] Реализовать единый `cancel`: restore initial + delete diff.
- [x] Реализовать `finish` для new/edit с применением mark-delete.
- [x] Зафиксировать no-return-to-draft после finish.

### Increment 3 — Send queue and promotion

- [x] Перевести queue на перенос `attachmentIds` без rebind attachment-records.
- [x] При `TempMessage -> Message` переносить ids без удаления файлов.
- [x] На fail-path не удалять attachments автоматически.
- [x] Убрать runtime-использование `TempConversation` (create/read/promote), оставить только durable `Conversation`.

### Increment 4 — Tests

- [ ] New draft cancel: delete all added.
- [ ] Edit cancel: delete only `(current - initial)`.
- [ ] Finish new/edit: перенос ids корректный, no-return-to-draft.
- [ ] Temp->Message promotion keeps attachments.
- [ ] Fail-path keeps attachments.
- [ ] Per-item statuses + computed overall deterministic.

## Acceptance criteria

- В `Attachment` нет ownership-полей.
- Единственный способ смены owner-контекста — перенос `attachmentIds` между Draft/TempMessage/Message.
- Удаление только по описанным lifecycle-событиям.
- Нет auto-cleanup на fail-path.

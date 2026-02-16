# Images support

Статус: планирование согласовано, реализация по инкрементам.

## Research

- См. `docs/research/images.md`.

## Scope now

- Фиксируем модель данных и инварианты.
- Начинаем реализацию с UI-инкремента (без storage/sync/provider payload на этом шаге).
- Используем только современный путь по новым гайдам Apple: `PhotosPicker` + `fileImporter`.
- `PHPickerViewController` в текущем плане не используем.
- `spatialMedia` не используем.

## Data model (agreed)

- `Attachment` — единственная сущность файла. `Asset` не используем.
- Один `Attachment` принадлежит ровно одному `Message` (`messageId: UUID`).
- Переиспользования файлов между сообщениями нет; many-to-many нет.
- Дедупликации нет (можно рассмотреть отдельно позже).

Поля `Attachment`:
- `id: UUID`
- `messageId: UUID`
- `kindRaw: String` + computed `kind`
- `mimeType: String`
- `width: Int`
- `height: Int`
- `byteSize: Int64`
- `sha256: String`
- `relativePath: String`
- `previewRelativePath: String`
- `createdAt: Date`
- `orderIndex: Int` (стабильный порядок во view/payload)
- `caption: String`

## Normalization contract

- В storage: `sha256`, `previewRelativePath`, `caption` храним как non-optional `String`; пустая строка означает отсутствие значения.
- В домене/DTO: эти поля представлены как optional (`nil` при пустой строке).
- Нормализация выполняется централизованно в mapping-слое storage <-> snapshot/DTO (не размазывать по фичам).

## Field invariants

- Текущий scope: поддерживаем только `AttachmentKind.image`.
- Для `image`: `width > 0` и `height > 0`.
- Для будущих non-image kind (если появятся): `width == 0` и `height == 0` до ввода отдельного контракта.
- `byteSize` должен соответствовать фактическому размеру файла по `relativePath`; проверка может выполняться async и не должна блокировать запись.
- `relativePath` хранится относительно корня `Application Support/Attachments` (имя каталога зафиксировать в реализации) и считается immutable после создания.

## Deletion policy

- `Message` остаётся с `soft delete` для sync (`is_deleted`).
- `Attachment` удаляется `hard delete`.
- При удалении сообщения attachments должны удаляться в том же транзакционном шаге; если шаг прерван, записи/файлы помечаются в очередь cleanup и гарантированно догрызаются фоновой job.
- Workflow удаления: удалить `Attachment` записи -> удалить файлы на диске.
- Без silent fallback: ошибки удаления файлов должны явно логироваться/обрабатываться.

## Increment boundary (next implementation step: UI-first)

- Реализовать UI-контрол добавления с кнопками:
- iOS/iPadOS: `Camera`, `Gallery`, `Attach File`.
- macOS: `Gallery`, `Attach File` (без камеры).
- `Gallery` реализовать через `PhotosPicker`.
- `Attach File` реализовать через `fileImporter`.
- Пока только голые колбэки на добавление (без сохранения/синка/отправки в provider).
- Для non-image через `Attach File` показывать подсказку "images only".

## Research: limits (size/count) across AI chat apps

## Server-backed synchronization

## Drag and drop: macOS (and possible iPad)

## Copy & Paste: files and external sources (e.g. browser)

# Images support

> Superseded: актуальная схема и дальнейший план перенесены в `docs/tasks/imagesv2.md`.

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
- Для draft используем тот же `Attachment`: `messageId == uuid_null` означает draft-state.
- Переиспользования файлов между сообщениями нет; many-to-many нет.
- Дедупликации нет (можно рассмотреть отдельно позже).

### Draft attachments (agreed)

- Вложения черновика — это обычные `Attachment` c `messageId == uuid_null`.
- На send делаем rebind owner: `messageId` меняется с `uuid_null` на `tempMessage/message id`.
- Promotion между разными таблицами/сущностями не нужен.
- На cancel/clear draft делаем hard-delete этих `Attachment` и их файлов.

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
- При несовпадении `byteSize`: помечаем запись как corrupted и запускаем cleanup (удаление записей/файлов по policy).
- `relativePath` хранится относительно корня `Application Support/Attachments` (имя каталога зафиксировать в реализации) и считается immutable после создания.
- `mimeType` определяем по `UTType`/декоду контента (magic/header), а не по расширению файла.
- При конфликте между расширением и фактическим содержимым доверяем содержимому.
- Если тип по содержимому не определяется — файл отклоняется с явной ошибкой.

## Deletion policy

- `Message` остаётся с `soft delete` для sync (`is_deleted`).
- `Attachment` удаляется `hard delete`.
- Автоматическое удаление attachments по send/session/inference failure не выполняем.
- Удаление attachments разрешено только в двух случаях:
- удалён owner (`draft`/`message`);
- пользователь явно удалил attachment вручную.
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

## Image normalization policy (agreed, no tiling)

- Тайлить длинные изображения не будем.
- Перед отправкой/подготовкой вложения для `image`:
- Пропекать EXIF orientation в пиксели до любых дальнейших шагов обработки и сохранения.
- Целевой color space для сохранённых артефактов: `sRGB`.
- Ограничить длинную сторону: `maxLongEdge = 2048 px` (пропорциональный downscale).
- Ограничить мегапиксели: `maxMegapixels = 4` (если выше, downscale дополнительно).
- Ограничить экстремальный aspect ratio: `maxAspectRatio = 8:1` (и `1:8`); если после downscale не проходит — показать явную ошибку.
- Формат:
- Фото без alpha: JPEG (`quality ~ 0.8`).
- Изображения с alpha/прозрачностью: PNG (не перекодировать в JPEG, чтобы не терять прозрачность).
- UX:
- После авто-оптимизации показывать короткую подсказку с исходным и итоговым размером (например `8200x1200 -> 2048x300`).
- Если изображение не удаётся привести к лимитам — явная ошибка.
- Валидация по каждому файлу отдельно: невалидные изображения автоматически исключаются из набора, валидные продолжают добавляться (partial accept, без отката всего выбора).

## Inference image context policy (cost-first)

- Image recall не поддерживаем.
- Для каждого нового inference отправляем не весь исторический набор изображений.
- Правило отбора:
- Идём по истории с конца.
- Берём только `user`-сообщения с attachments.
- Stop condition: первое сообщение, где `role != user`.
- В запрос попадают только изображения из этого непрочитанного хвоста user-сообщений.
- Изображения из более старых user-сообщений (до stop condition) не отправляем повторно.
- Если в непрочитанном хвосте изображений больше лимита — берём последние `10` изображений (от наиболее новых к более старым), остальные не отправляем.
- Если сработало ограничение до последних `10`, показываем верхний alert: "We can only send the last 10 images."

## Thumbnail policy

- Для каждого `image` создаём thumbnail `PNG 256x256`.
- Алгоритм: `aspectFill` + `center crop`.
- Практически: масштабируем изображение так, чтобы меньшая сторона стала `256`, затем кропаем центр до `256x256`.
- В UI thumbnail показываем размером `128x128`.
- В draft strip у каждого thumbnail есть маленькая круглая кнопка `X` для удаления.

## Thumbnail runtime memory policy

- Источник правды для preview: файл thumbnail на диске (`previewRelativePath`), не full-size image в RAM.
- В `ComposerDraft` храним только метаданные/пути для preview, без raw image bytes.
- В памяти держим только то, что отображается в текущем viewport thumbnail strip.
- При закрытии экрана/очистке draft освобождаем in-memory preview state; на диске остаются только файлы, привязанные к draft/message lifecycle.
- Стартовая реализация без отдельного глобального cache-слоя; при необходимости добавим explicit LRU позже отдельным шагом.

## Server-backed synchronization

## Drag and drop: macOS (and possible iPad)

## Copy & Paste: files and external sources (e.g. browser)

## Plan (checklist)

### Phase 0: Current baseline (already done)

- [x] В composer добавлены action buttons для вложений (platform-aware).
- [x] Подключены презентации `PhotosPicker` и `fileImporter`.
- [x] Для iOS добавлено открытие камеры (presentation-level).
- [x] Для галереи включён pre-limit по количеству выбора.
- [x] Для `fileImporter` включён post-limit (обрезка результата после выбора).
- [x] Рефактор драфтов: `ComposerDraft { text }` вместо string-only хранения.

### Phase 1: Draft attachments persistence and state

- [x] Расширить `ComposerDraft` полем `attachments: [AttachmentRef]` (ссылки на persisted `Attachment`).
- [x] Ввести persisted `Attachment` (id, kindRaw, mimeType, width, height, byteSize, sha256, originalRelativePath, previewRelativePath, createdAt, caption).
- [x] Ввести lightweight `AttachmentRef` для feature-state (id + UI status).
- [x] Добавить reducer actions: `addAttachments`, `removeAttachment`, `clearAttachments`.
- [x] Обновить `cancelEdit`/`beginEdit` инварианты для attachments в драфте.
- [x] Обновить тесты `ChatConversationFeature` на новый draft contract.
- [x] Зафиксировать storage lifecycle: intake сразу создаёт persisted `Attachment`; UI работает только через ссылки.

### Phase 2: Intake from pickers/camera/file

- [x] Прокинуть результаты `PhotosPicker` в reducer (не терять selected items).
- [x] Прокинуть результаты `fileImporter` в reducer.
- [x] Прокинуть capture result камеры в reducer.
- [x] Добавить user-visible ошибку для non-image в `Attach File` (images only).
- [x] Добавить per-item partial accept (невалидные отбрасываем, валидные принимаем).
- [x] Сразу после intake выполнять normalizer + запись файлов на диск + создание persisted `Attachment` (не держать сырые картинки в RAM).
- [x] Привязать intake completion к initiating `draftKey` (без перетекания вложений между чатами при async completion).
- [x] На send очищать persisted draft attachments (rows + files), а не только refs в draft state.
- [x] Для gallery all-fail path показывать user-visible ошибку (не молча дропать выбор).

### Phase 2.5: Shared intake orchestration in ChatRoot (Composer + Avatar Surface)

- [x] Вынести intake lifecycle orchestration из `ChatConversationFeature` в общий child reducer под `ChatRootFeature`.
- [x] Добавить общий intake pipeline/client (single implementation) для camera/gallery/file без дублирования между `ChatComposer` и `AvatarSurface`.

#### Intentional behavior (review note)

- [x] Conversation switch while editing is treated as hard exit from edit mode.
- [x] On `.setActiveConversation(...)` we do not restore pre-edit draft automatically.
- [x] Temporary edit draft/attachment cleanup on conversation switch is handled via explicit cancel/reset flow in root.
- [x] This is intentional UX: switching conversation means abandoning in-progress edit context.
- [x] Message edit entry from UI is temporarily disabled until attachment-aware edit flow is defined.

#### Send ownership invariant (approved)

Приоритет и порядок зависимостей для Phase 2.5:
- Сначала: внедряем ownership-инвариант (`send` -> `TempMessage` + snapshot/rebind активных intake-сессий + немедленная очистка draft UI).
- Затем: реализуем FIFO-очередь `SendWorkItem` как runtime-механизм, который доводит этот ownership до submit/cleanup.
- Если поведение очереди конфликтует с ownership-инвариантом, приоритет у ownership-инварианта.

Контракт:
- Intake всегда стартует в текущий draft.
- При старте intake job сразу фиксируем binding: `jobId -> ownerRef = .draft(draftAtStart)` и `conversationIdAtStart` (не через `activeDraftKey` на completion).
- На `send` синхронно создаём `TempMessage`, ставим соответствующий `SendWorkItem` в очередь, делаем snapshot множества `jobId` уже in-flight intake jobs и выполняем rebind ownerRef этих `jobId` на `.sendWorkItem(...)`.
- Порядок вокруг `send` должен быть атомарным: `send -> snapshot jobId set -> rebind -> create new draftKey`; новые `startIntake` принимаем только после этого и направляем в новый draft.
- Любой intake, начатый после этого `send`, идёт в новый драфт.
- Приземление результата происходит на completion: запись идёт в bound owner конкретного job (после rebind), а не в "что сейчас активно" в UI.
- Если completion приходит для job, чей draft-owner уже недоступен (чат переключён/драфт сброшен), результат не восстанавливает draft и уходит в cleanup/ignored+cleanup path.
- Результат: пользователь может сразу начинать набирать следующее сообщение, без конфликтов ownership вложений при overlapping sends.

- [x] Расширить текущий `AttachmentIntakeFeature.State` в root: хранить owner per job (`jobId -> ownerRef`, где ownerRef = `draft` или `sendWorkItem/tempMessage`) и progress/error, вместо неявной привязки к `activeDraftKey`.
- [x] Хранить owner map per job в root-state отдельно от draft UI state; owner map должен жить дольше очистки draft UI до completion/cleanup соответствующих jobs.
- [x] Имплементировать ownership в root строго по блоку `Send ownership invariant (approved)` выше (start in draft -> send snapshot/rebind -> completion lands by bound owner).
- [x] Упростить persisted ownership: `owner` вычисляется от `messageId` (`uuid_null` = draft), без отдельного `ownerKind`.
- [ ] Ввести root-level FIFO очередь `SendWorkItem` (per-send ownership), вместо single-slot cleanup, в соответствии с `Send ownership invariant (approved)`.
  - Каждый item хранит связку `sendRequestId + tempMessageId + conversationId + ownedAttachmentIds`.
  - `sendRequestId` используем как correlation id для provider callbacks и cleanup-маршрутизации.
  - `SendWorkItem` имеет фазу: `collecting -> readyToSubmit -> submitting -> done/failed`.
  - Источник истины для `readyToSubmit` — завершение rebounded intake jobs, а не `ownedAttachmentIds`.
  - Для барьера `readyToSubmit` завершение job = `success` или `failure/cancel` (в `failure/cancel` job завершён с `0` добавленных attachments).
  - `ownedAttachmentIds` — производный результат завершённых jobs (не критерий готовности).
  - Если у item нет rebounded jobs на момент создания (`0`), item сразу `readyToSubmit`.
  - Cleanup/finish/failure коррелируем строго по item id (без глобального `pendingSendCleanup`).
  - Поддержать overlapping sends без конфликтов ownership и без утечек файлов.
- [ ] Перевести runtime `flush` на очередь `SendWorkItem` (FIFO по ownership), а не на full pending scan.
  - Runtime scheduler отправляет только head item, затем переходит к следующему.
  - Submit concurrency: `1` in-flight submit per conversation (FIFO).
  - Переходы фаз `SendWorkItem` и cleanup должны быть сериализованы одним owner (root reducer/actor), чтобы избежать гонок конкурентных callbacks.
  - `tempHistory.pendingMessages(...)` оставляем для recovery/bootstrap, не как основной scheduler в активной сессии.
- [ ] TBD/TODO: Политика отказов для очереди отправки — `stop-the-line` vs `allow skip`; определить UX для retry/skip.
- [ ] Удостовериться тестами и ручной проверкой, что повторные переключения между surface во время intake не нарушают состояние/ownership.
- [ ] Обновить тесты на root-level orchestration и cross-surface continuity сценарии.

### Phase 3: Image processing pipeline

- [ ] Добавить `ImageNormalizer` (long edge, megapixels, aspect ratio).
- [ ] Пропекать EXIF orientation в пиксели перед нормализацией.
- [ ] Приводить выходные артефакты к `sRGB`.
- [ ] Добавить `ImageEncoder` policy: JPEG для non-alpha, PNG для alpha.
- [ ] Добавить thumbnail генерацию: `PNG 256x256` (`aspectFill` + `center crop`).
- [ ] Сохранять результат оптимизации для user hint (`from -> to`).
- [ ] Добавить явные ошибки normalizer/decoder/encoder.

### Phase 4: Persistence model and storage

- [ ] Добавить SwiftData модель `Attachment` по согласованной схеме.
- [ ] Добавить storage mapping с empty-string normalization (`nil <-> ""`).
- [ ] Добавить файловый layout под `Application Support/Attachments`.
- [ ] Зафиксировать immutable `relativePath` после создания.
- [ ] Добавить репозиторный API CRUD для attachments без dedup.

### Phase 5: Composer UI (thumbnail strip)

- [ ] Добавить thumbnail strip над `ChatComposerView` (над полем ввода/кнопками) с превью `128x128`.
- [ ] Показ strip только когда в draft есть attachments.
- [ ] Добавить удаление thumbnail из драфта (tap/remove).
- [ ] Добавить круглый `X` на каждом thumbnail для удаления.
- [ ] Добавить tap по thumbnail для открытия preview исходного изображения.
- [ ] Добавить состояние загрузки/ошибки на thumbnail.
- [ ] Добавить ограничение количества thumbnails в UI (с учётом picker limit).
- [ ] Сохранить текущий layout secondary/main actions без регрессий.
- [ ] Реализовать runtime memory policy для preview (без хранения raw image bytes в `ComposerDraft`).

### Phase 6: Message submit integration

- [ ] При send сохранять attachments вместе с user message.
- [ ] Реализовать order contract на уровне owner-структур (`ComposerDraft`/`Message` refs), без `Attachment.orderIndex`.
- [ ] Интегрировать inference image context policy (unread user tail only).
- [ ] Для inference не отправлять старые картинки за пределами stop condition (`role != user`).
- [ ] При обрезке image-context до лимита показывать верхний alert про отправку только последних `10` изображений.
- [ ] Добавить tests на selection policy для image context.

### Phase 7: Deletion and cleanup

- [ ] Удаление `Message` (soft) должно запускать hard-delete `Attachment`.
- [ ] Гарантировать файловый cleanup в том же transactional flow или через retry job.
- [ ] Добавить orphan cleanup job для сбоев удаления.
- [ ] Логировать ошибки удаления файлов через structured logging.
- [ ] Добавить тесты на cleanup/orphan scenarios.

### Phase 8: Server-backed sync

- [ ] Расширить server-backed message payload для attachments.
- [ ] Добавить sync mapping для attachment metadata.
- [ ] Гарантировать совместимость с текущими server-backed facet flows.
- [ ] Добавить обработку soft-delete message + hard-delete attachments на sync.
- [ ] Добавить интеграционные тесты local/server-backed parity.

### Phase 9: Input UX extensions

- [ ] Copy & Paste image/file из буфера обмена в draft attachments.
- [ ] Paste из внешних источников (браузер) с той же нормализацией.
- [ ] Drag and Drop на macOS (и iPad при поддержке) в composer.
- [ ] Переиспользовать общий ingestion pipeline для picker/paste/dnd.
- [ ] Добавить UX ошибки и hints для этих каналов.

### Phase 10: Final hardening

- [ ] Прогнать полный `make test`.
- [ ] Добавить targeted tests для limits/normalization/thumbnail generation.
- [ ] Проверить memory/disk impact на больших изображениях.
- [ ] Актуализировать `docs/CHANGELOG.md` и закрыть чекбоксы по факту.

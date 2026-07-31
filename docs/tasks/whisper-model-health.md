# STT provider selected-resource health and Whisper setup catalog

Статус: завершена.

## Контекст

- Приложение должно сохранять работоспособность с уже скачанной Whisper-моделью без доступа к сети.
- Текущий STT handshake и периодический probe вызывают `listModels`, а live-реализация Whisper загружает список удалённых моделей через `WhisperKit.recommendedRemoteModels`.
- `SttCapabilityFactory` уже выбирает concrete provider capability до создания `SttSession`. Health выбранного ресурса поэтому является ответственностью выбранной capability.
- `SttSession` хранит созданную capability и `ProviderSnapshot`; повторный dispatch по `ProviderSnapshot.kind` в отдельном health router не требуется.
- Идентификатор текущего выбранного ресурса хранится в `RoleSelectionRecord.resourceID`.
- `SetupAggregator.deriveSTTStatus` проверяет session failure и наличие выбранной модели в session inventory до проверки локального installable. Ошибка или неполный удалённый каталог поэтому может сделать исправную локальную модель недоступной для health.
- `WhisperSelectionFeature.State.invalidSelection` определяется только отсутствием модели в `modelSupport.supportedModels`. Локально валидная выбранная модель поэтому может отображаться как `Unavailable`, если удалённый каталог её не вернул.
- Вход в `WhisperSetupView` сейчас не инициирует загрузку каталога напрямую. Ручной Reload вызывает `refreshInventory(.stt)`, который переиспользует STT handshake и связывает ошибку каталога с состоянием всей STT-сессии.

## Цель

- Добавить проверку health текущего выбранного ресурса в контракт `SttCapability`.
- Реализовать единственный health path текущего инкремента в `WhisperSttCapability`.
- Использовать этот health path в STT handshake, periodic probe и setup health.
- Подтверждать готовность скачанной Whisper-модели по локальному installable и файлам без сетевого запроса.
- Проверять возможность скачивания через строгий удалённый Whisper-каталог только при отсутствии валидной локальной копии.
- Загружать удалённый каталог отдельно при входе в Whisper setup и по Reload.
- Использовать каталог для picker/download, сохраняя независимую готовность локальной выбранной модели.

## Контракт

- `SttCapability` предоставляет `health(resourceID:) async throws`.
- `SttSession` прокидывает `resourceID` в текущую concrete capability без повторного выбора provider adapter.
- Результат health разделяет:
  - `ready` — выбранный ресурс готов к транскрипции;
  - `requiresProvisioning` — ресурс подтверждён провайдером и требует скачивания;
  - `unavailable` — подтверждённый ответ провайдера не содержит выбранный ресурс.
- `WhisperSttCapability.health(resourceID:)` является единственным владельцем проверки выбранной Whisper-модели:
  1. использует `snapshot.kind` как namespace installable и проверяет ожидаемый `snapshot.storageKind == .appSupport`;
  2. проверяет installable snapshot, `localURL` и фактический размер файлов;
  3. возвращает `ready` без вызова удалённого каталога для complete installable с непустыми файлами;
  4. при отсутствии валидной локальной копии выполняет строгую удалённую проверку `resourceID`;
  5. возвращает `requiresProvisioning` только при наличии `resourceID` в подтверждённом удалённом каталоге;
  6. возвращает `unavailable`, если подтверждённый каталог не содержит `resourceID`.
- Ошибка provider service пробрасывается как `AppError` соответствующей причины и не преобразуется в `unavailable`.
- Локальный fallback-конфиг WhisperKit не считается подтверждённым удалённым ответом.
- Только `ready` завершает STT handshake через `markConnectionReady`.
- `requiresProvisioning` оставляет STT-сессию неготовой и публикует `.stt(.modelNotInstalled)`.
- `unavailable` оставляет STT-сессию неготовой и публикует отдельный контролируемый `AppError` недоступности выбранного ресурса.
- `listModels` остаётся операцией загрузки каталога и не используется как health выбранного ресурса.
- Ошибка catalog refresh отображается отдельно и не переводит локально готовую STT-сессию в failed.
- Автоматическая замена выбранной модели не выполняется.

## Минимальный инкремент

- [x] Добавить STT-scoped тип результата `ready / requiresProvisioning / unavailable`.
- [x] Добавить `health(resourceID:)` в `SttCapability`.
- [x] Прокинуть `health(resourceID:)` через `SttSession`.
- [x] Реализовать `WhisperSttCapability.health(resourceID:)`:
  - [x] проверить `snapshot.storageKind == .appSupport`;
  - [x] проверить installable snapshot по `.stt`, `snapshot.kind` и `resourceID`;
  - [x] проверить `isComplete`, `localURL` и фактический размер файлов;
  - [x] завершить локальную проверку результатом `ready` без сетевого запроса;
  - [x] выполнить строгую удалённую проверку только после local miss;
  - [x] вернуть `requiresProvisioning` или `unavailable` по подтверждённому ответу;
  - [x] исключить WhisperKit fallback из успешной удалённой проверки.
- [x] Перевести STT handshake на `session.health(resourceID:)` для текущего `RoleSelectionRecord.resourceID`.
- [x] Перевести STT periodic probe на тот же `session.health(resourceID:)`.
- [x] Применять результат health в session lifecycle:
  - [x] завершать handshake через `markConnectionReady` только для `ready`;
  - [x] представлять `requiresProvisioning` как `.stt(.modelNotInstalled)`;
  - [x] представлять `unavailable` отдельным контролируемым `AppError`;
  - [x] сохранять исходный `AppError` provider service.
- [x] Отделить STT catalog refresh от session handshake.
- [x] Инициировать catalog refresh при входе в Whisper setup.
- [x] Сохранить Reload на том же catalog-refresh пути.
- [x] Доставлять обновлённый inventory в `WhisperSelectionFeature`, даже когда provider ID и session phase не изменились.
- [x] Представить проверку выбранной модели состояниями pending / ready / requiresProvisioning / unavailable.
- [x] Формировать picker как объединение готовой локальной выбранной модели и актуального удалённого каталога без дубликатов.
- [x] Показывать ошибку remote catalog отдельно, сохраняя локальную модель выбранной, готовой и доступной для удаления.
- [x] Обновить `SetupAggregator`, чтобы он использовал результат provider health до remote inventory/session catalog failure.
- [x] Удалить ставшие неиспользуемыми STT handshake/list-model ветки в затронутом коде.

## Вне области

- Общий provider resource-health protocol или storage router.
- Подключение resource health к LLM и TTS.
- Общий helper локальной файловой валидности.
- Изменение probe-контрактов LLM и TTS.
- Кэширование удалённого каталога или пропуск catalog refresh по ранее загруженным данным.
- Автоматический выбор другой Whisper-модели при ошибке.
- Изменение download/transcription pipeline после результата `ready`.
- Миграция существующих provider/selection/installable данных.
- Изменение пользовательского языка или списка поддерживаемых Whisper-языков.

## Проверки

- [x] Capability: complete installable с непустыми файлами возвращает `ready` и не вызывает remote service.
- [x] Capability: отсутствующий или неполный installable проверяется через строгий удалённый каталог.
- [x] Capability: подтверждённый каталог с выбранным `resourceID` возвращает `requiresProvisioning`.
- [x] Capability: подтверждённый каталог без выбранного `resourceID` возвращает `unavailable`.
- [x] Capability: network failure не подменяется fallback-каталогом как успешной проверкой.
- [x] Capability: unsupported `storageKind` возвращает контролируемый `AppError`.
- [x] Registry: initial STT handshake проверяет только текущий `RoleSelectionRecord.resourceID`.
- [x] Registry: только `ready` переводит STT-сессию в connected/ready.
- [x] Registry: `requiresProvisioning`, `unavailable` и ошибка provider service остаются различимыми.
- [x] Registry: periodic STT probe для готовой локальной модели не вызывает `listModels`.
- [x] Registry: ошибка catalog refresh не переводит готовую локальную STT-сессию в failed.
- [x] Setup: вход на экран инициирует catalog refresh.
- [x] Setup: готовая локальная выбранная модель остаётся валидной и видимой, когда remote catalog её не содержит.
- [x] Setup: ошибка remote catalog показывается отдельно и не меняет local readiness.
- [x] Setup: remote-only модель доступна для выбора и скачивания, но не готова к транскрипции.
- [x] Setup: результат Reload применяется при неизменных provider ID и session phase.
- [x] Health: удаление или повреждение файлов обновляет статус после installable event.
- [x] Swift 6 concurrency diagnostics отсутствуют.

## Результат проверки

- Focused `xcodebuild` для `WhisperSelectionFeatureTests`, `WhisperSttCapabilityHealthTests` и `CapabilitySessionRegistryTests` выполнен успешно.
- В общем test target остаются два не относящихся к задаче предупреждения о deprecated `LogHandler.log(event:)` в history и LLM queue tests.

## Acceptance

- Health выбранной STT-модели вычисляется только `WhisperSttCapability.health(resourceID:)`.
- STT handshake, periodic probe и setup health используют один provider-owned health path.
- Готовая локальная модель не вызывает сетевой запрос каталога при handshake и periodic probe.
- Catalog refresh выполняется при входе в Whisper setup и по Reload независимо от session health.
- Локально готовая выбранная модель сохраняет готовность при offline, ошибке каталога и отсутствии её ID в успешном удалённом ответе.
- Remote-only модель считается доступной только после подтверждённого удалённого ответа и требует скачивания перед транскрипцией.
- Результаты health и ошибки catalog refresh представлены контролируемыми `AppError` без silent fallback.
- Build чистый, без Swift 6 concurrency warnings.

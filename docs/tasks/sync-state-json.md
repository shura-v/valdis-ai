# `HistorySyncState` SwiftData contract

> **Migration note.** Историческое имя файла сохранено, чтобы ссылки из задач продолжали работать. Хранилище курсоров синка больше не использует `sync/state.json` и переносится в SwiftData-сущности `HistorySyncState`/`HistorySyncMetadata`, добавленные в основной контейнер стораджа.

## Назначение и хранение

- `HistorySyncState` и `HistorySyncMetadata` включены в общий `ModelContainer`, который уже обслуживает репозитории диалогов (`Conversation`, `Message`, Temp-модели и т.д.). Это позволяет продвигать курсоры в той же транзакции, что и промоушен Temp → Message.
- Сущности находятся в выделенной `ModelConfiguration` (рабочее имя `historySyncState`), чтобы сбросы не затрагивали остальные таблицы. Конфигурация хранится рядом с существующей SQLite-базой приложения (`Application Support/Storage.sqlite`).
- Все чтения и записи выполняются через актор `HistorySyncStateClient`, который получает `ModelContext` из `StorageClient` и обновляет курсоры строго внутри `perform` блоков.

## Сущности

### `HistorySyncState`

| Поле | Тип | Обязательность | Значение по умолчанию | Описание |
| --- | --- | --- | --- | --- |
| `id` | `PersistentIdentifier` | ✅ | Автогенерация SwiftData | Первичный ключ записи. Не используется бизнес-логикой напрямую. |
| `conversationID` | `UUID` | ✅ | — | Идентификатор беседы. Хранится в верхнем регистре в логах, но в модели остаётся `UUID`.
| `lastSyncTimestamp` | `Date` | ✅ | `Date(timeIntervalSince1970: 0)` | Штамп последнего подтверждённого snapshot-а в UTC.
| `lastMessageID` | `UUID` | ✅ | `uuid_null` | Идентификатор последнего подтверждённого сообщения. Используется как тай-брейкер при равных таймстемпах.
| `snapshotBatchID` | `UUID` | ✅ | `uuid_null` | Последний успешно промоутированный batch, чтобы повторное применение snapshot-а оставалось идемпотентным.
| `updatedAt` | `Date` | ✅ | `Date()` при создании и переписывается при каждом `update` | Позволяет телеметрии вычислять `timeSinceLastSuccess` без обхода всей базы.

### `HistorySyncMetadata`

| Поле | Тип | Обязательность | Значение по умолчанию | Описание |
| --- | --- | --- | --- | --- |
| `id` | `PersistentIdentifier` | ✅ | Единственная строка | Используется как sentinel-запись. |
| `schemaVersion` | `Int` | ✅ | `1` | Инкрементируется при несовместимых изменениях модели. При несовместимости клиент вызывает `reset()`.
| `providerFingerprint` | `String` | ✅ | Пустая строка | Хэш активного провайдера/аккаунта. Смена значения → `reset()`.
| `consecutiveFailures` | `Int` | ✅ | `0` | Счётчик неудачных циклов snapshot-а. Watchdog может обнулять при успехе.
| `lastSuccessAt` | `Date` | ✅ | `Date(timeIntervalSince1970: 0)` | Используется для метрик и watchdog-а.

## Инварианты и доступ

1. **Единоличный доступ.** `HistorySyncStateClient` владеет собственным `ModelContext` и остаётся единственной точкой, которая читает/пишет сущности. Внешние компоненты получают курсоры только через его API (`load()`, `update(conversationID:cursor:)`, `markSnapshot(batchID:for:)`, `reset()`).
2. **Транзакции.** `update` выполняется внутри `ModelContext.perform` на фоновой очереди. Клиент читает текущее состояние, сравнивает `(timestamp, messageID)` и записывает только если входящие значения строго продвигаются вперёд. Промоушен Temp → Message и продвижение курсора используют один `ModelContext`, чтобы `save()` был атомарным.
3. **Инициализация записи.** При первом обращении к беседе создаётся запись с дефолтами (`lastSyncTimestamp = 1970`, `lastMessageID = uuid_null`). Temp-слой может читать эти значения без проверок на optional.
4. **Идемпотентность.** Поле `snapshotBatchID` предотвращает повторную обработку того же batch-а: если входящий batch совпадает с сохранённым, клиент не трогает курсоры и возвращает `noProgress`.
5. **Сброс.** `reset()` выполняет targeted delete в конфигурации `historySyncState` и пересоздаёт sentinel `HistorySyncMetadata` с дефолтами. Операция вызывается при bump'е `schemaVersion` или смене `providerFingerprint`.
6. **Телеметрия.** После успешного цикла `update` обновляет `consecutiveFailures = 0` и `lastSuccessAt = now`. При ошибке наружный код вызывает `recordFailure()` для инкремента счётчика — это требуется Phase 3 watchdog-у.
7. **Life-cycle.** При удалении приложения основной SwiftData контейнер очищается целиком. После переустановки актор пересоздаёт записи с дефолтами в конфигурации `historySyncState`.

## API ожидания

- `load()` возвращает структуру `SyncCursor` (`timestamp`, `messageID`, `snapshotBatchID`) и метаданные (`consecutiveFailures`, `lastSuccessAt`).
- `update(conversationID:cursor:)` атомарно записывает курсор, если `(timestamp, messageID)` продвинулись вперёд, и проставляет `snapshotBatchID` входящего батча.
- `markSnapshot(batchID:for:)` обновляет только `snapshotBatchID` и `updatedAt`, когда live-поток подтверждает Temp без продвижения курсора.
- `reset()` удаляет записи конфигурации `historySyncState`, пересоздаёт metadata и возвращает дефолтный курсор (`1970`, `uuid_null`).

## Почему SwiftData

- **Совместимость с temp-first.** Таблицы живут в том же контейнере, что и `Message`/`TempMessage`, поэтому промоушен и продвижение курсора выполняются одной транзакцией `ModelContext.save()` без JSON IO.
- **Безопасность при сбоях.** SwiftData гарантирует целостность через WAL. Мы сохраняем атомарность без `replaceItemAt` и получаем встроенный механизм миграций (`schemaVersion`).
- **Расширяемость.** Дополнительные агрегаты добавляются через новые поля или сущности, оставаясь в конфигурации `historySyncState` и не затрагивая остальные таблицы.

## Требования к тестам

- Юнит-тесты `HistorySyncStateClientTests` создают временный SwiftData контейнер с конфигурацией `historySyncState`, проверяют прогресс курсора, сброс по `providerFingerprint` и идемпотентность `snapshotBatchID`.
- Интеграционные тесты синка используют in-memory контейнер основной схемы, чтобы удостовериться, что промоушен Temp → Message и обновление `HistorySyncState` происходят в одной транзакции.

Эти правила заменяют прежний контракт `sync/state.json` и должны оставаться источником правды для `HistorySyncStateClient` и temp-first фаз синка.

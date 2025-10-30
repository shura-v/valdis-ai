# Temp-first sync & inference epic

> **Scope.** Единый эпик, закрывающий temp-first подтверждение истории, хранение курсоров и интеграцию инференса до полноценного двустороннего синка. Фазы выполняются строго последовательно: каждая следующая стартует только после закрытия чек-листа предыдущей.

## Phase 1 — Temp-слой и UI перекрытие

### Цели
- Создать устойчивые модели `TempMessage`/`Message`, чтобы пользовательские и ассистентские сообщения появлялись мгновенно и сохраняли оба идентификатора.
- Обеспечить корректное перекрытие Temp/Durable в UI без мерцаний и дублирования.

### План работ
1. Поднять Temp-хранилище и репозитории, убедившись, что записи переживают рестарт приложения и сброс сети.
2. Настроить редьюсеры, чтобы при отправке сообщения создавалась пара Temp-записей с финальными ID и `isAcknowledged = false`.
3. Вью моделям и спискам сообщений добавить перекрытие Temp/Durable по идентификатору, сохранив сортировку.

### Acceptance checklist
- [ ] UI показывает Temp-сообщения поверх durable-слоя без мерцаний после рестартов.
- [ ] Повторная отправка одного и того же сообщения не создаёт дубликатов в Temp.
- [ ] Snapshot отсутствует: Temp остаются временными, пока не появится подтверждение.

## Phase 2 — Snapshot-барьер и промоушен

### Цели
- Запустить snapshot-синк как единственный источник подтверждений и зафиксировать барьер, блокирующий durable-мутации до завершения snapshot-а.
- Реализовать батчевый промоушен Temp → Message и монотонное продвижение курсора.
- Внедрить `HistorySyncStateClient`, хранящий курсоры в SwiftData сущностях [`HistorySyncState`](sync-state-json.md) внутри общего контейнера стораджа с атомарными обновлениями и сбросом при смене провайдера или версии.

### План работ
1. **Барьер синка.** При входе в `ChatConversationFeature` стартовать два параллельных эффекта: snapshot-запрос истории и подписку на live-события. Snapshot возвращает полный батч сообщений и служебный штамп `conversation.sync.completed`. Пока snapshot не завершён, `ConversationOperationQueue` и `response.create` удерживаются в состоянии `suspended`.
   - Live-подписка фиксирует событие `conversation.sync.started` и после этого может маркировать Temp, но не имеет права писать в durable.
   - Повторные открытия экрана переиспользуют уже запущенный snapshot: барьер снимается один раз после подтверждения завершения.
2. **Промоушен как единый батч.** После получения snapshot-а вызвать транзакцию SwiftData/SQLite, чтобы промоутить все Temp-сообщения из батча за один `perform {}`.
   - Порядок действий: (a) `messages.upsert` с входящими DTO, (b) `temp.delete` по тем же ID, (c) обновить курсор `lastSyncTimestamp` / `lastMessageID` только если новые значения строго больше прошлых.
   - Транзакция выполняется на фоновой очереди, но барьер закрывается только после `commit`. При сбое повторяем всю последовательность.
3. **Live-события до завершения snapshot-а.** Пока барьер активен, все `message.created`/`message.updated` из live-потока находят соответствующий Temp и проставляют `isAcknowledged = true`. Durable-слой остаётся неизменным, чтобы snapshot имел право голоса первым.
   - Если live-событие относится к Temp, отсутствующему в локальном сторадже, оно кладётся в «неразрешённые ack-и» и повторно применяется после завершения snapshot-а.
   - После снятия барьера live-события продолжают подтверждать Temp, но промоушен запускается сразу в конце каждого батча.
4. **`HistorySyncStateClient`.** Реализовать актор, обслуживающий SwiftData сущности [`HistorySyncState`](sync-state-json.md) в конфигурации `historySyncState` общего контейнера.
   - `update(for:cursor:)` выполняет `ModelContext.perform`, чтобы сравнить курсор и продвинуть запись при строгом росте `(timestamp, messageID)`.
   - `reset()` удаляет записи `HistorySyncState` и `HistorySyncMetadata`, пересоздаёт sentinel и возвращает дефолтный курсор (`1970-01-01T00:00:00.000Z`, `uuid_null`).
   - Конфигурация `historySyncState` инициализируется лениво внутри существующего `ModelContainer` и валидирует `schemaVersion`/`providerFingerprint` при каждой загрузке.

### Реализация по задачам

1. **Оркестровка барьера.** Расширить `HistorySyncCoordinator`, чтобы он поднимал барьер snapshot-а, запускал гидратацию и live-подписку параллельно и блокировал `ConversationOperationQueue`/`response.create` до завершения промоушена батча.
2. **Транзакционный промоушен.** В `MessagesRepository.promote(tempBatch:)` (или эквивалентном слое хранения) собрать единый `perform {}` с `upsert Message` → `delete Temp` → продвижение курсора при строгом сравнении `(timestamp, messageID)`.
3. **Live-события во время snapshot-а.** `HistorySyncCoordinator` через `ServerBackedHistoryProvider` маршрутизирует `HistorySyncEvent.message*` в `TempMessagesRepository`: пока `barrierState == .raised`, обрабатываем только `TempMessage.isAcknowledged` или добавляем запись в очередь «unresolved acks» без обращения к durable-слою. После снятия барьера координатор переигрывает очередь и запускает `MessagesRepository.promote(tempBatch:)` для подтверждённых батчей. Покрыть интеграционным тестом в `ValdisTests/HistorySyncCoordinatorLiveEventsTests.swift`.
4. **`HistorySyncStateClient`.** Реализовать актор `HistorySyncStateClient` (`Valdis/Core/HistorySync/HistorySyncStateClient.swift`) с методами `load()`, `update(conversationID:cursor:)`, `markSnapshot(batchID:for:)` и `reset()`, который работает поверх конфигурации `historySyncState` общего SwiftData контейнера. Обновления выполняются через `ModelContext.perform`, а `reset()` очищает конфигурацию и пересоздаёт sentinel `HistorySyncMetadata`. Тесты в `ValdisTests/HistorySyncStateClientTests.swift` используют in-memory контейнер.
5. **Идемпотентность повторного snapshot-а.** Дополнить `HistorySyncCoordinator`, чтобы он сравнивал входящий `SyncCursor` со значением из `HistorySyncStateClient` и пропускал запись, если курсор не продвигается вперёд. Повторные батчи не меняют checkpoint и логируются как no-op. Проверить в `ValdisTests/HistorySyncCoordinatorTests.swift`, что идентичные snapshot-циклы не откатывают состояние.

### Архитектура и контракты

- **Потоки синка.** Snapshot, live-подписка и промоушен управляются `HistorySyncCoordinator`. Координатор держит флаги `snapshotState = pending | running | completed` и `barrierState = raised | released`, чтобы TCA-редьюсер читал статус без гонок.
- **Temp-репозиторий.** Хранит флаги `isAcknowledged` и `snapshotBatch` (UUID). При получении snapshot-а все записи из батча получают новый `snapshotBatch`, что позволяет повторно применять тот же батч без дубликатов.
- **Durable-репозиторий.** `MessagesRepository.promote(tempBatch:)` принимает `TempPromotionBatch` с массивом DTO, штампом `snapshotCompletedAt` и идентификатором батча. Функция выполняет транзакцию и возвращает продвинутый курсор, чтобы координатор сравнил его с текущим значением.
- **Курсор синка.** `HistorySyncStateClient` хранит карту по `ConversationID`. В памяти держит `struct SyncCursor { timestamp: ISO8601Date, messageID: UUID }`. Обновления возможны только по правилу `timestamp` строго растёт, а при равенстве сравниваются uppercase UUID.
- **Ошибки и откаты.** Если транзакция промоушена падает, барьер остаётся поднятым, `HistorySyncStateClient` не обновляется, а live-подписка продолжает выставлять `isAcknowledged`. Повтор snapshot-а перезапустит промоушен.

### Сценарии повторного старта

1. **Повторный snapshot без прогресса.** Если сервер прислал тот же батч, локальный промоушен проверит `snapshotBatch` и обнаружит, что все сообщения уже подтверждены. Курсор не отматывается: сравнение с текущим checkpoint-ом блокирует запись.
2. **Смена провайдера или bump версии.** До старта нового snapshot-а вызываем `HistorySyncStateClient.reset()`, чтобы очистить конфигурацию `historySyncState` и поднять барьер «с чистого листа». Курсор возвращается к `uuid_null`, Temp-буфер очищается, и snapshot поднимает новые сообщения как первый запуск.
3. **Offline/ошибка записи.** Если `ModelContext.save()` завершился ошибкой, барьер не снимаем. Следующий цикл повторяет транзакцию до успешного сохранения и обновления `HistorySyncState`.

### Acceptance checklist
- [ ] Snapshot блокирует запуск `response.create` до завершения цикла, промоушен выполняется атомарно.
- [ ] `HistorySyncState` обновляется только после успешного промоушена и хранится в конфигурации `historySyncState` внутри основного контейнера стораджа.
- [ ] Повторный запуск snapshot-а не отматывает курсор назад, даже при идентичных батчах.

## Phase 3 — Watchdog, ретраи и очереди

### Цели
- Повторять snapshot при сбоях с коротким интервалом (~5 секунд) и триггерами из жизненного цикла.
- Настроить очереди `ConversationOperationQueue`, чтобы после снятия барьера возобновлять отложенные `response.create` и дозировать повторные отправки.
- Собрать телеметрию `sync_start/success/failure`, `cursor_advanced`, `cursor_reset_due_to_version`, счётчики `consecutiveFailures` и `timeSinceLastSuccess`.

### План работ
1. Watchdog перезапускает snapshot по расписанию и по событиям foreground/реконнекта, ожидая `conversation.sync.started` перед новым циклом.
2. После завершения snapshot-а очередь операций переоценивает Pending-команды и отправляет `response.create` для всех Temp с `isAcknowledged = false`.
3. Повторные `response.create` используют идемпотентность сервера и логируют задержки подтверждений.
4. Телеметрия фиксируется на каждом цикле синка и при сбросах `HistorySyncStateClient`.

### Acceptance checklist
- [ ] Watchdog гарантирует повторный запуск snapshot-а после сбоев и при возвращении в foreground.
- [ ] Очередь операций возобновляет отложенные запросы сразу после снятия барьера.
- [ ] Метрики и логи покрывают все успешные и неуспешные циклы.

## Phase 4 — Интеграция провайдеров и стораджа

### Цели
- Передавать курсоры (`lastSyncTimestamp`, `lastMessageID`) во все REST и WebSocket маршруты, ожидая отсортированные батчи.
- Гарантировать, что `HistorySyncStateClient` остаётся единственным владельцем конфигурации `historySyncState` и обрабатывает `reset()` без пользовательского прогресса.
- Поддержать Temp-first поток во всех редьюсерах инференса (барьер, подтверждения, очередь) и документировать финальный сценарий.

### План работ
1. Провайдерские клиенты и капабилити принимают курсоры, возвращают батчи с монотонным `updatedAt` и не дублируют сообщения.
2. UI и редьюсеры обрабатывают завершение snapshot-а, чтобы последовательность «промоушен → возобновление очереди → запуск новых запросов» была детерминированной.
3. Обновить документацию (`docs/inference.md`, `docs/chat-history-sync-plan.md`, `docs/architecture.md`, done-фазы) по мере выполнения этапов, чтобы описания соответствовали фактическому поведению.

### Acceptance checklist
- [ ] Провайдеры и очереди используют курсоры и работают идемпотентно с повторными батчами.
- [ ] Сброс `HistorySyncStateClient.reset()` очищает конфигурацию `historySyncState` и инициирует полный ресинк без прогресс-бара.
- [ ] Документация отражает актуальную последовательность temp-first потока.

## Phase 5 — Двусторонний синк (upstream reconcile)

### Цели
- Вставить `reconcile(up)` между `hydrate` и `flush`, чтобы локальные create/edit/delete поднимались до возобновления подписки.
- Сохранить последовательность `attach → hydrate → reconcile(up) → flush → subscribe` во всех root-сценариях.
  - Параллельный запуск `hydrate` и `subscribe` под snapshot-барьером из Phase 2 остаётся обязательным: live-канал стартует вместе с гидратацией, но выходит из барьера только после `reconcile(up)` и `flush`.
- Обеспечить идемпотентный diff Temp + Durable проекций и наблюдаемость reconcile.

### План работ
1. Обновить boot sequence `ChatRootFeature`, `SessionCoordinator` и интеграционные тесты, подтверждающие новую последовательность и повторный запуск после ошибок.
2. Расширить `SelectionChangeMonitor` и `SelectionContextProvider`, чтобы смена провайдера/history-режима инициировала `reconcile(up)` и дожидалась завершения перед `flush`.
3. В `ConversationOperationQueue` реализовать маппинг diff-а в операции (`conversation.create`, `message.edit`, ...), добавив ретраи и телеметрию `reconcile_start/success/failure`.
4. Отдельно логировать объём поднятых операций и предупреждения о конфликтах без зашумления лога.

### Acceptance checklist
- [ ] Root-интеграционный тест покрывает `attach → hydrate → reconcile(up) → flush → subscribe` и повторный запуск после ошибки.
- [ ] Selection/History тесты подтверждают одноразовый подъём локальных diff-ов без повторной отправки.
- [ ] Телеметрия фиксирует длительность и объём reconcile, предупреждения не переходят в шум.

## Финальная приёмка и документация

- Обновить `docs/done/v2-phase*.md`, `docs/done/session-migration-plan.md` и `docs/architecture.md`, когда epic завершён, чтобы последовательность temp-first и reconcile отражалась в истории.
- Зафиксировать итоговое состояние в `docs/inference.md` и `docs/chat-history-sync-plan.md`, оставив их источниками правды для поведения редьюсеров и стораджа соответственно.
- Убедиться, что `docs/tasks/sync-state-json.md` остаётся синхронизированным с фактической схемой SwiftData контейнера и ссылками на реализованные фазы.

## Зависимости и блокеры

- Phase 5 стартует только после закрытия чек-листа Phase 4 и подтверждения требований из [`docs/tasks/sync-state-json.md`](sync-state-json.md).
- Любые изменения барьера snapshot-а или Temp-потока сначала описываются здесь, затем раскатываются по кодовой базе и документации.

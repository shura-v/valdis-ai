# Инференс LLM

## Общий конвейер
> 🔗 **Temp-first confirmation — часть конвейера инференса:** сетевые `response.create` выполняются только после промоушена `Temp → Message`, а новое состояние разговора фиксируется snapshot-синком. Ниже весь поток сведён в единый сценарий.

1. `ChatConversationFeature` буферизует введённый текст, при необходимости создаёт новую беседу, пишет снапшот сообщения, помечает активность и переводит беседу в состояние `sending`, после чего инициирует сброс буфера.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L156-L268】
2. `flushEffect` запрашивает активный дескриптор провайдера, проверяет необходимость сетевого подключения и повторно помечает беседу как `sending`, затем формирует `ProviderResponseCreateEvent` и вызывает `chatWorkflow.submit` для фактического запуска инференса; успешный запуск немедленно обновляет состояние беседы на `streaming`, чтобы UI увидел старт до прихода `responseCreated`.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L562-L592】
3. `ChatWorkflowCoordinator` собирает промпт, отменяет предыдущий ответ при необходимости, резервирует `LlmSession` через реестр и передаёт туда `LlmInferenceRequest`, отслеживая активный `responseID` для последующего завершения.【F:Valdis/Core/Dependencies/ChatWorkflowClient.swift†L115-L168】【F:Valdis/Core/Dependencies/ChatWorkflowClient.swift†L221-L276】
4. Сессия создаётся через `SessionRegistry`: фабрика капабилити строит конкретный адаптер, `LlmSession` хранится до завершения и гарантированно сворачивается через `teardown` при освобождении ключа.【F:Valdis/Core/Dependencies/ChatWorkflowClient.swift†L329-L344】【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L647-L694】
5. `LlmSession` определяет модель владения историей (client/server), на лету подключает очередь операций и транслирует события всем подписчикам через `AsyncStream`, автоматически отдавая `connected`, ошибки и терминальные статусы.【F:Valdis/Core/v2/Sessions/Llm/LlmSession.swift†L14-L142】【F:Valdis/Core/v2/Sessions/Llm/LlmSession.swift†L164-L193】
6. Обработчик событий в `ChatConversationFeature` импортирует новые сообщения, обновляет состояние беседы (`streaming`, `idle`, `error`) и регистрирует терминальные события в workflow, чтобы освободить трекинг активного ответа.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L432-L547】【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L609-L616】

> ⚠️ `InferenceWorkflowRunner` не участвует в стандартной цепочке `chatWorkflow.submit`. Редьюсер формирует `ProviderResponseCreateEvent` и сразу передаёт его в `ChatWorkflowCoordinator`, который сам резервирует `LlmSession` и запускает капабилити без вызовов легаси-провайдерских API.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L562-L588】【F:Valdis/Core/Dependencies/ChatWorkflowClient.swift†L116-L180】
> `InferenceWorkflowRunner` используется только в realtime-маршруте. После демонтажа провайдерского слоя сервер возвращает ошибку на `provider.response.create`, пока v2-оркестратор не переедет на capability-ветку.【F:Valdis/Core/Infrastructure/Networking/Realtime/RealtimeRoutes.swift†L130-L210】

## Temp-first confirmation flow

### Обзор и сценарий

1. При открытии `Conversation` одновременно запускаем подписку на live-события и snapshot-синк. Подписка даёт свежие события, но любые durable-мутации откладываются, пока не завершится синк; если пользователь мгновенно переключается на соседний чат, уже запущенный синк не отменяем, чтобы он дошёл до подтверждения.
2. Отправка сообщения всегда пишет пару `TempMessage` (user + ассистент) с финальными идентификаторами и `isAcknowledged = false`. Сетевой `response.create` блокируется, пока активен snapshot: барьер защищает восстановление состояния от гонок.
3. Как только snapshot возвращает запись, тот же ID считается подтверждённым. Промоушен `Temp → Message` выполняется в одной транзакции, курсор двигается только вперёд относительно чекпоинта.
4. Live `message.created`/`message.updated`, пришедшие во время синка, лишь проставляют `isAcknowledged = true` на соответствующих `TempMessage`, не трогая durable-слой.
5. После завершения синка выполняем два шага: (a) батчевый промоушен всех `TempMessage` с `isAcknowledged = true`, повторно проверяя монотонность курсора; (b) последовательную отправку `response.create` для оставшихся `TempMessage` c `isAcknowledged = false`, потому что барьер снят.
6. Новая `Conversation` (локальная или после реконнекта) живёт под тем же барьером: пустой snapshot считается подтверждением курсора, Temp-записи позволяют показать старт диалога без ожидания сервера.

### Поведение при сбоях и переключениях

- UI всегда показывает Temp-записи поверх durable-слоя. Атомарный `upsert Message` + `delete Temp` в момент промоушена исключает мерцания списка.
- При реконнекте или восстановлении из офлайна применяются те же правила: пока синк не подтвердил идентификаторы, Temp-записи остаются временными, а сетевые вызовы не отправляются.
- Быстрые переключения между чатами не отменяют текущий синк. Благодаря этому Temp-подтверждение завершится без лишних ретраев.
- Повторные попытки синка запускаем на коротком цикле (каждые 5 секунд по умолчанию или реже по лимитам бэкенда), но перед стартом каждого цикла ждём служебное событие `conversation.sync.started`, которое сервер шлёт до расчёта дельты. Это исключает параллельные запросы и перегрузку.

### Оценка безопасности

- **Защитные стороны.** Разделение Temp/Durable и жёсткий барьер на время синка защищают от гонок и дублирования: live-поток не сможет продвинуть курсор раньше snapshot-а, а промоушены выполняются транзакционно.
- **Гарантированная идемпотентность.** Клиентские ID остаются источником истины, поэтому реконнекты не создают дублей и не меняют ссылки в UI.
- **Слабые места.** Snapshot — единственная «точка истины»: если он задерживается, возвращает частичный срез или не стартует, Temp-записи зависнут. Альтернативный подход с немедленной отправкой требует других гарантий (идемпотентность API, throttling), но хотя бы даёт серверу шанс принять запрос и подтвердить его в следующем синке. Здесь прогресс блокируется полностью до восстановления snapshot-циклов.
- **Вывод.** Stage C требует watchdog-а и агрессивных ретраев: без них temp-first превращается в ловушку, где одиночный сбой оставляет пользователя с навсегда зависшим сообщением.

### Риски сценария «отправляем во время snapshot-а»

> Обсуждаемый упрощённый сценарий: при входе в `Conversation` одновременно стартуют snapshot и подписка, пользователь сразу отправляет сообщение, актор хранит записи в `TempMessage`. Пока snapshot не завершён, live-события помечают существующие temp-строки `isAcknowledged = true`; `response.create` запускается немедленно и после подтверждения сервера переводит соответствующие записи из `false` в `true`. Как только snapshot завершился, актор промоутит все `TempMessage` с `isAcknowledged = true`.

- **Разрыв между snapshot и live-ACK.** Если snapshot вернул срез без нового сообщения, а live-поток не прислал подтверждение (из-за задержек или отвалившегося соединения), Temp-запись зависнет в состоянии `false`. Барьер защищает от этого тем, что не выпускает `response.create` до окончания snapshot-а — мы точно знаем, что сервер получил дельту. При параллельном запуске нужен отдельный watchdog, который переотправит запрос и дождётся ack либо следующего snapshot-а.
- **Дубликаты от snapshot-а.** Сервер может включить новое сообщение в snapshot, несмотря на то что ack ещё не дошёл. К моменту промоушена запись уже появится в durable-слое и temp-промоушен должен обойтись без повторного `insert`. Придётся проверять существование записи, что усложнит транзакцию и делает промоушен неидемпотентным без дополнительного `upsert`-контроля.
- **Риск гонок курсора.** Продвижение курсора после snapshot-а должно учитывать сообщения, которые уже получили ack во время синка. Если мы продвинем курсор на основании snapshot-а и не учтём live-acks, следующая итерация может повторно запросить ту же страницу, потому что курсор «отстаёт» от live-потока.
- **Порядок `response.created` → `message.created`.** При параллельной отправке сервер может прислать `response.created` раньше, чем snapshot подтвердит `message.created`. UI увидит подтверждённый ответ, хотя durable-слой ещё пустой. При текущем барьере это невозможно: пока нет snapshot-а, `response.create` не уходит наружу.

> Итог: сценарий «отправляем во время snapshot-а» сокращает задержку, но требует дополнительных гарантий (watchdog ack-ов, `upsert` на промоушене и логику выравнивания курсора). Пока эти меры не зафиксированы, базовый барьер остаётся более предсказуемым.

### Повторная отправка и нагрузка на сервер

- После снятия барьера отправляем через `response.create` все `TempMessage` с `isAcknowledged = false`, включая накопленные во время офлайна или перед падением клиента.
- Сервер обязан обрабатывать повторные `response.create` с тем же ID идемпотентно (200/204 либо no-op); иначе клиент зациклится или потеряет сообщение.
- Между повторной отправкой и завершением snapshot-а мы по-прежнему полагаемся на snapshot как единственный триггер промоушена. Если сервер подтвердит `create`, но задержит запись в snapshot, повтор может изменить `updatedAt` или нарушить ordering, поэтому мониторим такие случаи и ограничиваем пачки.
- Даже в однопользовательском сценарии возможен всплеск запросов после длительного офлайна. Добавляем локальное дозирование (батчинг или throttling) и логируем долгие подтверждения.

### Политика повторных синков

- **Короткий цикл попыток.** Если синк завершился с ошибкой или был прерван, повторяем каждые 5 секунд (или реже по лимитам сервера). Каждый цикл стартует только после получения `conversation.sync.started`.
- **Триггеры.** Перезапускаем синк при выходе приложения из бэкграунда, после сетевых реконнектов и при смене активного `Conversation`.
- **Стартовая гарантия.** При первом открытии беседы синк запускается немедленно, даже если предыдущий цикл ещё не стартовал.

### Этапы внедрения

1. **Stage A — Temp-слой без промоушена.** Создать устойчивые модели `TempMessage`/`Message`, настроить UI-проекцию, убедиться, что Temp переживают рестарт и содержат оба ID.
2. **Stage B — Snapshot-подтверждение и барьеры.** Подвесить durable-мутации во время синка, реализовать батчевый промоушен `Temp → Message`, двигать курсор только вперёд, запускать очередь `response.create` после снятия барьера.
3. **Stage C — Watchdog и ретраи.** Настроить короткий цикл повторных синков (5 секунд по умолчанию), триггеры из жизненного цикла, переотправку `TempMessage` с `isAcknowledged = false` с защитой от перегрузки и логированием.
4. **Stage D — Выделенный процесс синка (опционально).** Вынести snapshot-сервис, настроить watchdog между live- и snapshot-процессами, сохранить атомарность промоушена.
5. **Stage E — Двусторонний синк при смене провайдера.** Реализовать downstream → upstream reconcile, создавать отсутствующие разговоры, сохранять клиентские ID и обрабатывать конфликты через diff. Старт этапа заблокирован до завершения чек-листа temp-first синка и инференса (см. раздел «Совместный план внедрения temp-first синка и инференса») и выполнения требований из [`docs/tasks/sync-state-json.md`](tasks/sync-state-json.md).

### Совместный план внедрения temp-first синка и инференса

> Цель — выполнить temp-first барьер, хранение курсоров и поведение редьюсеров за один этап, чтобы не разводить синк и инференс по разным релизам.

1. **Хранилище курсоров и API**
   - `HistorySyncStateClient` реализует схему из [`sync/state.json`](tasks/sync-state-json.md), хранит файл в `Application Support/sync/state.json`, сбрасывает его при смене провайдера или версии и не синхронизирует в iCloud.
   - Все вызовы редьюсеров и провайдеров используют актор, а не прямой доступ к файлу; при сбросе прогресс-бар не показываем — UI опирается на Temp-сообщения.
2. **Барьер в редьюсере**
   - Открытие `Conversation` одновременно запускает snapshot и live-подписку; пока snapshot не завершён, `response.create` откладывается.
   - Промоушен `Temp → Message` выполняется батчево после snapshot-а, курсор продвигается строго монотонно в одной транзакции.
3. **Интеграция провайдеров**
   - REST и WebSocket запросы передают `(lastSyncTimestamp, lastMessageID)` и ожидают отсортированные ответы (`updatedAt`, `id`).
   - Live-потоки, полученные во время синка, только подтверждают Temp-записи (`isAcknowledged = true`) и не изменяют durable-слой.
4. **Очереди и повторные отправки**
   - После завершения snapshot-а очереди `ConversationOperationQueue` переоцениваются и возобновляют отложенные `response.create`.
   - Повторные `response.create` для Temp-записей (`isAcknowledged = false`) запускаются дозированно и полагаются на идемпотентность сервера.
5. **Телеметрия и контроль**
   - Логируем `sync_start`, `sync_success`, `sync_failure`, `cursor_advanced`, `cursor_reset_due_to_version`, а также счётчики `consecutiveFailures` и `timeSinceLastSuccess`.
   - Watchdog повторяет синк каждые ~5 секунд при сбоях, триггерится foreground/реконнектами и описан подробнее в [`docs/chat-history-sync-plan.md`](chat-history-sync-plan.md).

### Чек-лист

- [ ] Snapshot гарантированно включает новые сообщения или инициирует повторный синк по таймауту.
- [ ] Промоушен выполняется транзакционно (`upsert` + `delete`) для каждого батча, курсор хранится монотонно.
- [ ] UI корректно перекрывает `Temp` и `Message` по идентификатору без мерцаний.
- [ ] Watchdog повторяет синк по расписанию и триггерам, переотправки `response.create` идемпотентны и дозированы.
- [ ] (Опционально) Выделенный процесс синка не нарушает атомарность промоушена.
- [ ] Двусторонний синк пересобирает разговоры при смене провайдера, сохраняя идентификаторы.

### Тесты

- Интеграция: happy-path Stage B — промоушен после snapshot-а, отсутствие дублей и мерцаний.
- Интеграция: Stage C — сбой синка запускает повтор через короткий цикл и после foreground, `response.create` идемпотентен.
- Интеграция: Stage E — смена провайдера создаёт разговор на новом сервере и поднимает локальную дельту без потери ID.
1. `TransportFactory` для on-device дескрипторов отдаёт локальный исполнитель без сетевых подключений, минуя REST и WebSocket транспорты.【F:Valdis/Core/v2/Transports/TransportFactory.swift†L37-L63】
2. Такие провайдеры (Apple TTS, Whisper и локальные Ollama) попадают под `conversationAuthority = .client`, поэтому очередь операций не создаётся и история ведётся полностью на стороне клиента.【F:Valdis/Core/v2/Providers/ProviderDescriptor.swift†L74-L87】【F:Valdis/Core/v2/Sessions/Llm/LlmSession.swift†L36-L60】
3. Проверка `requiresConnection` возвращает `false` для `.onDevice`, поэтому `flushEffect` не блокирует отправку даже при отсутствии сети — инференс выполняется сразу в локальном адаптере.【F:Valdis/Core/Dependencies/ChatWorkflowClient.swift†L197-L199】【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L562-L569】

## ConnectionType = `.http`
1. На macOS bootstrap поднимает Ollama по умолчанию: создаётся экземпляр с `storageKind = .providerLocal`, `connectionType = .http` и базовым URL `http://localhost:11434`. Это значит, что веса лежат вне песочницы, а инференс требует локальный HTTP-сервер провайдера.【F:Valdis/Core/Composition/SelectionBootstrapper.swift†L40-L78】【F:Valdis/Core/Config/ProviderDefaults.swift†L9-L18】
2. `TransportFactory` для такого дескриптора выбирает REST-транспорт, который выполнит линейные ретраи поверх HTTP-запросов и не поддерживает переиспользование соединений.【F:Valdis/Core/v2/Transports/TransportFactory.swift†L37-L57】
3. `OllamaLlmCapability` формирует POST `/api/generate`, стримит JSON-чанки через `URLSession.bytes`, и каждая порция текста конвертируется в события `token`/`done`; недоступность сервера приводит к `URLError`, который завершает поток с ошибкой. Проверка `requiresConnection` пропускает `.http`, поэтому `flushEffect` запускает запрос сразу, без ожидания `.connected`.【F:Valdis/Core/v2/Capabilities/OllamaLlmCapability.swift†L170-L355】【F:Valdis/Core/Dependencies/ChatWorkflowClient.swift†L197-L199】【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L562-L569】
4. `OllamaLlmCapability` теперь напрямую обслуживает HTTP-дескрипторы: актор формирует запросы `/api/generate`, публикует `responseCreated`, накапливает текст и отдаёт `messageCreated` + `responseCompleted`, а при отмене или ошибке — `responseCancelled`/`responseFailed`. Поток `LlmSessionEvent` больше не проходит через переходный мост и управляется самой capability.【F:Valdis/Core/v2/Capabilities/OllamaLlmCapability.swift†L200-L355】

## ConnectionType = `.serverBacked`
1. Для WebSocket-провайдеров выбирается серверный транспорт: `.serverBacked × remote` использует полноценное соединение с heartbeat, `.serverBacked × onDevice` — локальный туннель без heartbeats, но с тем же протоколом остановки.【F:Valdis/Core/v2/Transports/TransportFactory.swift†L4-L52】
2. `ProviderDescriptor` помечает такие инстансы как `conversationAuthority = .server`, и `LlmSession` создаёт очередь `ConversationOperationQueue`, чтобы повторять команды до подтверждения сервером.【F:Valdis/Core/v2/Providers/ProviderDescriptor.swift†L74-L87】【F:Valdis/Core/v2/Sessions/Llm/LlmSession.swift†L36-L109】
3. При старте сессии редьюсер добавляет отложенные операции (create/edit/delete) в очередь и вызывает `performServerBackedLifecycle` — attach → hydrate → flush. Застревание очереди приводит к повторному фолу редьюсера, чтобы показать пользователю ошибку запуска беседы.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L369-L407】
4. Сама очередь сериализует операции, повторяет их по политике ретраев и останавливается с флагом `stalled`, если лимит попыток исчерпан; тогда редьюсер поднимает `_conversationCreationFailed`.【F:Valdis/Core/v2/Conversations/ConversationOperationQueue.swift†L1-L109】【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L394-L401】
5. `SessionRegistry` поднимает WebSocket и REST транспорты через `TransportFactory` и передаёт их в `ServerBackedLlmCapability`. Capability шлёт REST-запросы (`GET /v1/llm/models`, `POST /v1/llm/responses`, `DELETE /v1/llm/responses/{id}`), параллельно подписываясь на `transport.events()` и немедленно эмитя `.connected` и `.responseCreated`. Она хранит активные `responseID`, вызывает `transport.cancel(.command)` при отмене, пробрасывает `transport.provisioningEvents()` и буферизует события до появления подписчика.【F:Valdis/Core/v2/Capabilities/LlmCapabilityFactory.swift†L63-L108】【F:Valdis/Core/v2/Capabilities/ServerBackedLlmCapability.swift†L1-L335】
6. Очередь операций использует `ServerBackedConversationsFacet`, который формирует `POST/PATCH/DELETE /v1/conversations` с теми же заголовками авторизации, что и основной инференс. Фасет разделяет `RestConnection` с capability, поэтому повторные попытки и операции очереди идут по одному транспорту.【F:Valdis/Core/v2/Conversations/Facets/ServerBackedConversationsFacet.swift†L1-L74】【F:Valdis/Core/v2/Capabilities/ServerBackedLlmCapability.swift†L69-L106】

## Работа с хранилищем бесед
1. Создание или повторное использование беседы сопровождается вызовами `conversations.createWithId`, `messages.upsert`, `markActivity` и `updateConversationState(.sending)`, чтобы мгновенно показать сообщение в истории и синхронизировать таймстемпы.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L185-L266】
2. Каждое событие `messageCreated` импортирует DTO в репозиторий сообщений и обновляет `lastActivity`, сохраняя последовательность и порядок сообщений в БД.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L464-L481】
3. Терминальные события (`responseCreated`, `responseCompleted`, `responseFailed`, `responseCancelled`) меняют `ConversationState` (`streaming`, `idle`, `error`) и одновременно регистрируют событие в workflow, чтобы координатор очистил `activeResponses`.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L484-L547】【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L609-L616】
4. Вспомогательные функции `markActivity` и `updateConversationState` выполняют запись через соответствующие клиенты, проглатывая сбои, чтобы UI оставался отзывчивым даже при временных ошибках БД.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L627-L645】

## Полный переход на v2

Переход не требует поддержки production или сохранения обратной совместимости, поэтому план можно выполнить последовательными PR без параллельного провайдерского слоя v1:

1. **Выделить нативные v2-капакабилити для HTTP-провайдеров.** Логика `OllamaProvider.startStreamingCompletion` и связанные с ней DTO переезжают в новую реализацию `LlmCapability`, которая напрямую публикует `LlmSessionEvent` и больше не завязана на `LLMProvider`.
2. **Переключить фабрику на новые реализации.** `LlmCapabilityFactory.liveValue` начинает возвращать нативные капабилити вместо переходного `legacyBridged`, а `SessionRegistry` создает `LlmSession` с ними по умолчанию.
3. **Удалить переходный адаптер.** После того как все поставщики покрыты v2, удалить `LegacyLlmCapabilityAdapter` и все пути, которые его конструируют, включая вспомогательный контекст логов.
4. **Упростить workflow-клиент.** Очистить `ChatWorkflowClient` от веток и телеметрии, которые существовали ради переходного моста, и обновить тесты, чтобы они ожидали только v2-события.
5. **Снести провайдерские интерфейсы v1.** После очистки клиентского слоя удалить протокол `LLMProvider`, его реализации, а также кодеки/DTO, которые использовались только мостом.

### Как будет выглядеть OllamaCapability

После выполнения шагов 1–3 появится полноценный `OllamaCapability`, реализующий протокол `LlmCapability` напрямую. Он:

- берёт конфигурацию из `ProviderDescriptor` (`connectionType = .http`, `conversationAuthority = .client`),
- создаёт REST-запросы и парсит поток токенов без посредника `LLMProvider`,
- публикует события `LlmSessionEvent` (`responseCreated`, `token`, `responseCompleted`/`responseFailed`) и сразу завершает сессию при ошибке подключения,
- отдаёт `CapabilityMetadata` с тем же идентификатором модели, что и текущий `OllamaProvider`, чтобы миграция не затронула сохранённые беседы.

После внедрения этого капабилити фабрика `LlmCapabilityFactory.liveValue` сможет возвращать его напрямую, и `OllamaProvider` останется только в истории git.

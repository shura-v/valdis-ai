# Инференс LLM

## Общий конвейер
> 🔗 **Синхронизация и отправка сообщений подчиняются temp-first confirmation барьеру из [`docs/tasks/new-flow.md`](tasks/new-flow.md).** Этот документ остаётся источником истины: все сетевые `response.create` выполняются только после промоушена `Temp → Message`, а новое состояние разговора фиксируется snapshot-синком.

1. `ChatConversationFeature` буферизует введённый текст, при необходимости создаёт новую беседу, пишет снапшот сообщения, помечает активность и переводит беседу в состояние `sending`, после чего инициирует сброс буфера.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L156-L268】
2. `flushEffect` запрашивает активный дескриптор провайдера, проверяет необходимость сетевого подключения и повторно помечает беседу как `sending`, затем формирует `ProviderResponseCreateEvent` и вызывает `chatWorkflow.submit` для фактического запуска инференса; успешный запуск немедленно обновляет состояние беседы на `streaming`, чтобы UI увидел старт до прихода `responseCreated`.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L562-L592】
3. `ChatWorkflowCoordinator` собирает промпт, отменяет предыдущий ответ при необходимости, резервирует `LlmSession` через реестр и передаёт туда `LlmInferenceRequest`, отслеживая активный `responseID` для последующего завершения.【F:Valdis/Core/Dependencies/ChatWorkflowClient.swift†L115-L168】【F:Valdis/Core/Dependencies/ChatWorkflowClient.swift†L221-L276】
4. Сессия создаётся через `SessionRegistry`: фабрика капабилити строит конкретный адаптер, `LlmSession` хранится до завершения и гарантированно сворачивается через `teardown` при освобождении ключа.【F:Valdis/Core/Dependencies/ChatWorkflowClient.swift†L329-L344】【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L647-L694】
5. `LlmSession` определяет модель владения историей (client/server), на лету подключает очередь операций и транслирует события всем подписчикам через `AsyncStream`, автоматически отдавая `connected`, ошибки и терминальные статусы.【F:Valdis/Core/v2/Sessions/Llm/LlmSession.swift†L14-L142】【F:Valdis/Core/v2/Sessions/Llm/LlmSession.swift†L164-L193】
6. Обработчик событий в `ChatConversationFeature` импортирует новые сообщения, обновляет состояние беседы (`streaming`, `idle`, `error`) и регистрирует терминальные события в workflow, чтобы освободить трекинг активного ответа.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L432-L547】【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L609-L616】

> ⚠️ `InferenceWorkflowRunner` не участвует в стандартной цепочке `chatWorkflow.submit`. Редьюсер формирует `ProviderResponseCreateEvent` и сразу передаёт его в `ChatWorkflowCoordinator`, который сам резервирует `LlmSession` и запускает капабилити без вызовов `LLMProvider.handleProviderResponseCreate`.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L562-L588】【F:Valdis/Core/Dependencies/ChatWorkflowClient.swift†L116-L180】
> `InferenceWorkflowRunner` используется только в realtime-маршруте, где сервер делегирует событие в провайдера (например, Ollama), а тот уже проксирует его раннеру.【F:Valdis/Core/Infrastructure/Networking/Realtime/RealtimeRoutes.swift†L212-L239】【F:Valdis/Core/Infrastructure/Providers/OllamaProvider.swift†L133-L141】

### Temp-first confirmation и новые беседы

- Когда редьюсер создаёт новую `Conversation`, он всё равно записывает черновые `TempMessage` и помечает разговор как `sending`, но сетевой `response.create` остаётся заблокированным до завершения первого snapshot-синка. Это повторяет шаги 1–5 и пункт 8 в разделе «Детали исполнения» [`new-flow`](tasks/new-flow.md#детали-исполнения).
- Snapshot с пустым телом (новая беседа на сервере) всё равно считается подтверждением курсора: после получения мы атомарно промоутим Temp-записи, двигаем чекпоинт и лишь затем выпускаем отложенные `response.create` в `ChatWorkflowCoordinator`.
- При реконнекте или восстановлении из офлайна мы используем те же правила: UI показывает Temp-записи, а барьер снимается только после того, как синк подтвердит, что сервер согласовал идентификаторы и готов принять дельту.
- Пользователь может быстро прыгать между беседами: активный snapshot-синк не отменяем, если переход занял считанные секунды, чтобы не терять подтверждение Temp-записей и не запускать лишних ретраев.
- Повторные попытки синка можно запускать чаще, вплоть до каждых 5 секунд, но каждый цикл ждёт служебное событие `conversation.sync.started`, которое сервер отправляет сразу перед расчётом дельты; без него новый синк не стартует, чтобы не навешивать параллельные запросы на бэкенд.

## ConnectionType = `.onDevice`
1. `TransportFactory` для on-device дескрипторов отдаёт локальный исполнитель без сетевых подключений, минуя REST и WebSocket транспорты.【F:Valdis/Core/v2/Transports/TransportFactory.swift†L37-L63】
2. Такие провайдеры (Apple TTS, Whisper и локальные Ollama) попадают под `conversationAuthority = .client`, поэтому очередь операций не создаётся и история ведётся полностью на стороне клиента.【F:Valdis/Core/v2/Providers/ProviderDescriptor+ConversationAuthority.swift†L3-L15】【F:Valdis/Core/v2/Sessions/Llm/LlmSession.swift†L36-L60】
3. Проверка `requiresConnection` возвращает `false` для `.onDevice`, поэтому `flushEffect` не блокирует отправку даже при отсутствии сети — инференс выполняется сразу в локальном адаптере.【F:Valdis/Core/Dependencies/ChatWorkflowClient.swift†L197-L199】【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L562-L569】

## ConnectionType = `.http`
1. На macOS bootstrap поднимает Ollama по умолчанию: создаётся экземпляр с `storageKind = .providerLocal`, `connectionType = .http` и базовым URL `http://localhost:11434`. Это значит, что веса лежат вне песочницы, а инференс требует локальный HTTP-сервер провайдера.【F:Valdis/Runtime/SelectionBootstrapper.swift†L40-L78】【F:Valdis/Core/Config/ProviderDefaults.swift†L9-L18】
2. `TransportFactory` для такого дескриптора выбирает REST-транспорт, который выполнит линейные ретраи поверх HTTP-запросов и не поддерживает переиспользование соединений.【F:Valdis/Core/v2/Transports/TransportFactory.swift†L37-L57】
3. `OllamaProvider.startStreamingCompletion` формирует POST `/api/generate`, стримит JSON-чанки через `URLSession.bytes`, и каждая порция текста конвертируется в события `token`/`done`; недоступность сервера приводит к `URLError`, который завершает поток с ошибкой. Проверка `requiresConnection` пропускает `.http`, поэтому `flushEffect` запускает запрос сразу, без ожидания `.connected`.【F:Valdis/Core/Infrastructure/Providers/OllamaProvider.swift†L71-L128】【F:Valdis/Core/Dependencies/ChatWorkflowClient.swift†L197-L199】【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L562-L569】
4. `LegacyLlmCapabilityAdapter` оборачивает поток: после запуска он эмитит `responseCreated`, накапливает дельты в сообщении и в зависимости от исхода посылает `responseCompleted`, `responseCancelled` или `responseFailed`. Название подчёркивает, что это временный мост: HTTP-провайдеры всё ещё реализованы через старый `LLMProvider`, и адаптер даёт им работать внутри v2-пайплайна, пока не появятся нативные капабилити. `flushEffect` сразу переводит беседу в `streaming`, чтобы отразить старт инференса, а терминальные события возвращают `idle`/`error`. Вся работа выполняется внутри сессии, так что `InferenceWorkflowRunner` здесь не задействован: запрос даже не выходит в realtime-маршрут `handleProviderResponseCreate`.【F:Valdis/Core/v2/Capabilities/LegacyLlmCapabilityAdapter.swift†L3-L172】【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L484-L528】【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L562-L592】

## ConnectionType = `.serverBacked`
1. Для WebSocket-провайдеров выбирается серверный транспорт: `.serverBacked × remote` использует полноценное соединение с heartbeat, `.serverBacked × onDevice` — локальный туннель без heartbeats, но с тем же протоколом остановки.【F:Valdis/Core/v2/Transports/TransportFactory.swift†L4-L52】
2. `ProviderDescriptor` помечает такие инстансы как `conversationAuthority = .server`, и `LlmSession` создаёт очередь `ConversationOperationQueue`, чтобы повторять команды до подтверждения сервером.【F:Valdis/Core/v2/Providers/ProviderDescriptor+ConversationAuthority.swift†L3-L15】【F:Valdis/Core/v2/Sessions/Llm/LlmSession.swift†L36-L109】
3. При старте сессии редьюсер добавляет отложенные операции (create/edit/delete) в очередь и вызывает `performServerBackedLifecycle` — attach → hydrate → flush. Застревание очереди приводит к повторному фолу редьюсера, чтобы показать пользователю ошибку запуска беседы.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L369-L407】
4. Сама очередь сериализует операции, повторяет их по политике ретраев и останавливается с флагом `stalled`, если лимит попыток исчерпан; тогда редьюсер поднимает `_conversationCreationFailed`.【F:Valdis/Core/v2/Conversations/ConversationOperationQueue.swift†L1-L109】【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L394-L401】

## Работа с хранилищем бесед
1. Создание или повторное использование беседы сопровождается вызовами `conversations.createWithId`, `messages.upsert`, `markActivity` и `updateConversationState(.sending)`, чтобы мгновенно показать сообщение в истории и синхронизировать таймстемпы.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L185-L266】
2. Каждое событие `messageCreated` импортирует DTO в репозиторий сообщений и обновляет `lastActivity`, сохраняя последовательность и порядок сообщений в БД.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L464-L481】
3. Терминальные события (`responseCreated`, `responseCompleted`, `responseFailed`, `responseCancelled`) меняют `ConversationState` (`streaming`, `idle`, `error`) и одновременно регистрируют событие в workflow, чтобы координатор очистил `activeResponses`.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L484-L547】【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L609-L616】
4. Вспомогательные функции `markActivity` и `updateConversationState` выполняют запись через соответствующие клиенты, проглатывая сбои, чтобы UI оставался отзывчивым даже при временных ошибках БД.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L627-L645】

## Полный переход на v2

Переход не требует поддержки production или сохранения обратной совместимости, поэтому план можно выполнить последовательными PR без параллельной поддержки legacy-пути:

1. **Выделить нативные v2-капакабилити для HTTP-провайдеров.** Логика `OllamaProvider.startStreamingCompletion` и связанные с ней DTO переезжают в новую реализацию `LlmCapability`, которая напрямую публикует `LlmSessionEvent` и больше не завязана на `LLMProvider`.
2. **Переключить фабрику на новые реализации.** `LlmCapabilityFactory.liveValue` начинает возвращать нативные капабилити вместо `legacyBridged`, а `SessionRegistry` создает `LlmSession` с ними по умолчанию.
3. **Удалить переходный адаптер.** После того как все поставщики покрыты v2, удалить `LegacyLlmCapabilityAdapter` и все пути, которые его конструируют, включая вспомогательный контекст логов.
4. **Упростить workflow-клиент.** Очистить `ChatWorkflowClient` от веток и телеметрии, которые существовали ради legacy-моста, и обновить тесты, чтобы они ожидали только v2-события.
5. **Снести legacy-интерфейсы провайдера.** После очистки клиентского слоя удалить протокол `LLMProvider`, его реализации, а также кодеки/DTO, которые использовались только мостом.

### Как будет выглядеть OllamaCapability

После выполнения шагов 1–3 появится полноценный `OllamaCapability`, реализующий протокол `LlmCapability` напрямую. Он:

- берёт конфигурацию из `ProviderDescriptor` (`connectionType = .http`, `conversationAuthority = .client`),
- создаёт REST-запросы и парсит поток токенов без посредника `LLMProvider`,
- публикует события `LlmSessionEvent` (`responseCreated`, `token`, `responseCompleted`/`responseFailed`) и сразу завершает сессию при ошибке подключения,
- отдаёт `CapabilityMetadata` с тем же идентификатором модели, что и текущий `OllamaProvider`, чтобы миграция не затронула сохранённые беседы.

После внедрения этого капабилити фабрика `LlmCapabilityFactory.liveValue` сможет возвращать его напрямую, и `OllamaProvider` останется только в истории git.

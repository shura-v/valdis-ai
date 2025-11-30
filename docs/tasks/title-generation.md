# Title Generation

## Контекст
- В `PromptTemplateClient.titlePrompt` и `PromptOrchestrator` уже описан системный промпт для генерации коротких названий, но его пока никто не вызывает.
- Списки бесед отображают `Conversation.displayTitle`, поэтому чаты без названия уходят в fallback «New chat (date)», и пользователь должен вручную придумывать название даже после нескольких сообщений.
- Нам нужен автоматический бэкенд, который умеет придумать название как только в чате появились пользовательские и ассистентские сообщения, и который в будущем можно будет вызвать повторно по кнопке перегенерации.

## Требования
- Генерируем название только для бесед:
  - у которых `ConversationSnapshot.title` пустой / `nil`;
  - есть хотя бы одно `MessageSnapshot` с `role == .user` и одно с `role == .assistant`;
  - `ConversationSnapshot.state == .idle` (никаких стримингов и незавершённых ответов).
- Генератор должен работать в фоне: не блокируем `LocalMessageFacet`/`ServerBackedMessageFacet`, не трогаем UI.
- Используем существующий `PromptOrchestrator` в режиме `.title`, язык берём из `AppSettings.languageCode`, параметры (`LLMParams`) из текущего `.llm` selection.
- История для промпта: достаточно последних 20–30 сообщений (user/assistant), отфильтрованных от пустых строк.
- Результат не нормализуем, пропускаем через `ConversationCommandsClient.rename` (чтобы обновление прошло через тот же фасет, что и ручные переименования) и транслируем `conversation.updated` через `RealtimeEventEmitter`.
- Логируем каждую попытку (`Logger(label: "Conversations.TitleGenerator")`) с conversationId, количеством сообщений и исходом (success/failure/skip).
- Должна быть возможность вызвать генерацию ещё раз (будущая кнопка): API генератора принимает `force: Bool`, который игнорирует проверку на пустой title, но всё равно проверяет остальные условия (idle, обе роли, активная сессия).

## План реализации

### 1. Сервис генерации
- Новый actor `ConversationTitleGenerator` (в Core/v2/Conversations):
  - зависимости: `capabilitySessions`, `inferenceSessions`, `promptOrchestrator`, `chatSelection` (для языка/LLMParams), `messages`, `conversations`, `conversationCommands`, `date`, `uuid`, `eventEmitter`.
  - публичный метод `requestGeneration(conversationId: UUID, force: Bool = false)`.
  - хранит `inflight: Set<UUID>` и `lastAttempt: [UUID: Date]`, чтобы не запускать конкурирующие задачи и не перегенерировать чаще, чем раз в N секунд (например, 30).
  - `requestGeneration` делает раннюю валидацию (title пустой, idle, обе роли, нет других задач). После проверки создаёт `Task` внутри актора и сбрасывает `inflight` в `defer`.

### 2. Сбор контекста
1. `conversations.snapshot(id)` → проверяем `state` и текущий title (если `force == false`).
2. `messages.latestMessages(id, limit: 30)` → фильтруем по `role`, убеждаемся, что обе роли присутствуют, и строим `[MessageSnapshot]` в хронологическом порядке.
3. Ранний выход, если условия не выполнены (логируем `skipped_reason`).

### 3. Подготовка промпта
- Разрешаем язык: `appSettings.languageCode`.
- Забираем `LLMParams` из `chatSelection.llmSelection()`.
- Собираем `PromptEnvelope` через `promptOrchestrator.makeEnvelope(mode: .title, history: filteredHistory, params: params, config: promptConfigResolver(provider, params))`.
- Для совместимости с `ServerBackedLlmCapability` создаём фиктивный `ConversationItemsCreateEvent.Item` с текстом `"Generate title"` (реальный контекст уже в system/history).
- Формируем `LlmInferenceRequest`:
  - `conversationID`: новый `UUID()` (чтобы не трогать реальную беседу).
  - `requestID/responseID`: новые UUID, чтобы отделить поток от реального чата.
  - `prompt`: `"Generate a concise chat title"`.
  - `history`: `filteredHistory`.
  - `promptEnvelope`: собранный `.title`.
  - `promptMode: .title`.

### 4. Запуск inference
- Через `capabilitySessions.withLlmSession` получаем `(session, sessionState)`. Проверяем `sessionState.phase == .connected`, `sessionState.provider != nil`.
- Отправляем `InferenceCommand(sessionState: sessionState, request: request)` напрямую через `inferenceSessions.runInference`.
- Обрабатываем `LlmResponseResult`:
  - `.completed` → берём `message.text`.
  - `.failed/.cancelled` → логируем, откладываем перезапуск (не пробрасываем в UI).
- Результат используем как есть: промпт уже запрещает кавычки, эмодзи и форматирование, а также ограничивает длину (см. `PromptTemplateClient.titlePrompt`).
- Если модель вернула пустую строку, логируем `empty_result` и выходим.

### 5. Применение названия
- Через `conversationCommands.rename(id, title)` отправляем rename, чтобы весь цикл прошёл через тот же маршрут, что и ручное переименование (включая realtime нотификацию).
- В тестовых конфигурациях можно вызывать напрямую `conversations.rename` и мокать `conversationCommands`.
- После rename завершаем задачу; отдельный `Effect` в UI не нужен.

### 6. Точки входа
- `InferenceRunner.handleMessageCreated` → после успешной записи ассистентского сообщения вызываем `titleGenerator.requestGeneration(conversationId)`.
- `ServerBackedMessageFacet.promoteMessage` → аналогично после промоушена ассистентского сообщения.
- Дополнительно: при загрузке списка бесед можно запустить `Task` по всем последним N беседам, чтобы догенерировать старые чаты (с проверкой `lastAttempt`).

### 7. Будущая кнопка
- Храним `force: Bool` параметр и публичный метод `regenerate(conversationId:)`, чтобы UI мог вызвать тот же сервис, не трогая внутренний пайплайн. Достаточно прокинуть dependency в `ChatListFeature`/`ChatConversationFeature`.

## Тесты
- Unit-тесты на `ConversationTitleGenerator`:
  - с моками `messages`, `conversations`, `conversationCommands`, `inferenceSessions`.
  - кейсы: пропуск, когда нет ассистентских сообщений / state не idle / title уже задан.
  - успешная генерация → rename вызывается с текстом, который вернула модель.
  - сбой `runInference` → rename не вызывается, логируется ошибка, `inflight` очищается.
- Интеграционные (тестовый `LocalMessageFacet`/`ServerBackedMessageFacet`):
  - после ассистентского сообщения генератор вызывается ровно один раз.
  - повторная попытка игнорируется, пока первая ещё в полёте.

## Открытые вопросы
- Какой лимит сообщений/символов включать в историю? (20/30? учитывать токены?).
- Нужен ли экспоненциальный backoff при постоянных ошибках генерации или достаточно простого `lastAttempt` + логирование?
- Стоит ли хранить «авто-тайтл» отдельно от пользовательского, чтобы при ручном переименовании можно было предложить версию от модели?
- Нужно ли синхронизировать генерацию с history sync (например, не запускать, пока история не промоутится в durable)?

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
- Результат не нормализуем, сохраняем напрямую через `ConversationRepo.rename` и сразу шлём `conversation.updated` через `RealtimeEventEmitter`, чтобы все клиенты получили новый заголовок.
- Логируем каждую попытку (`Logger(label: "Conversations.TitleGenerator")`) с conversationId, количеством сообщений и исходом (success/failure/skip).
- Должна быть возможность вызвать генерацию ещё раз (будущая кнопка): API генератора принимает `force: Bool`, который игнорирует проверку на пустой title, но всё равно проверяет остальные условия (idle, обе роли, активная сессия).

## План реализации

### 1. Сервис генерации
- Новый actor `ConversationTitleGenerator` (в Core/v2/Conversations):
  - зависимости: `conversationRepo`, `messageRepo`, `RealtimeEventEmitter`, `InferenceSessionsClient`, `PromptOrchestrator`, `promptConfigResolver`, `languageResolver`, `IdGenerator`.
  - публичный метод `requestGeneration(conversationId: UUID, force: Bool = false)`.
  - хранит `inflight: Set<UUID>` и `lastAttempt: [UUID: Date]`, чтобы не запускать конкурирующие задачи и не перегенерировать чаще, чем раз в N секунд (например, 30).
  - `requestGeneration` делает раннюю валидацию (title пустой, idle, обе роли, нет других задач). После проверки создаёт `Task` внутри актора и сбрасывает `inflight` в `defer`.

### 2. Сбор контекста
1. `conversations.snapshot(id)` → проверяем `state` и текущий title (если `force == false`).
2. `messages.latestMessages(id, limit: 30)` → фильтруем по `role`, убеждаемся, что обе роли присутствуют, и строим `[MessageSnapshot]` в хронологическом порядке.
3. Ранний выход, если условия не выполнены (логируем `skipped_reason`).

### 3. Подготовка промпта
- Разрешаем язык: `appSettings.languageCode`.
- Берём `LLMParams` и `SessionState.provider` из исходного `InferenceRequest`, который уже использовался для генерации ассистентского ответа.
- Собираем `PromptEnvelope` через `promptOrchestrator.makeEnvelope(mode: .title, history: filteredHistory, params: request.params, config: promptConfigResolver(request.session.provider, request.params))`.
- Для совместимости с `ServerBackedLlmCapability` создаём фиктивный `ConversationItemsCreateEvent.Item` с текстом `"Generate title"` (реальный контекст уже в system/history).
- Формируем `LlmInferenceRequest`:
  - `conversationID`: новый `UUID()` (чтобы не трогать реальную беседу).
  - `requestID/responseID`: новые UUID, чтобы отделить поток от реального чата.
  - `prompt`: `"Generate a concise chat title"`.
  - `history`: `filteredHistory`.
  - `promptEnvelope`: собранный `.title`.
  - `promptMode: .title`.

### 4. Запуск inference
- Переиспользуем `request.session` / `request.model` и запускаем отдельный `InferenceCommand` через `InferenceSessionsClient` (с новым conversationId, чтобы не влиять на основную историю).
- Обрабатываем `LlmResponseResult`:
  - `.completed` → берём `message.text`.
  - `.failed/.cancelled` → логируем, откладываем перезапуск (не пробрасываем в UI).
- Результат используем как есть: промпт уже запрещает кавычки, эмодзи и форматирование, а также ограничивает длину (см. `PromptTemplateClient.titlePrompt`).
- Если модель вернула пустую строку, логируем `empty_result` и выходим.

### 5. Применение названия
- Сохраняем заголовок через `ConversationRepo.rename` и сразу рассылаем `ConversationUpdatedEvent` по websocket, чтобы все клиенты увидели обновление.
- После rename завершаем задачу; отдельный `Effect` в UI не нужен.

### 6. Точки входа
- **Единый серверный хук.** Независимо от того, говорит ли пользователь с Mac напрямую или через iPhone (server-backed), разговор возвращается в `.idle` только после `ConversationResponseCompleted`. Именно в этом месте (`InferenceRunner.finalizeCompletion`) Mac вызывает `titleGenerator.requestGeneration(...)`.
- **Клиенты (iPhone/Mac UI)** ничего не делают: `ServerBackedMessageFacet` просто отправляет команды по websocket, а генерация/rename живёт на Mac (через `ConversationRepo` + `RealtimeEventEmitter`).

### 7. UI-триггер
- В списке чатов добавляем пункт контекстного меню “Update title with AI”, который вызывает `ConversationTitleGenerator.requestGeneration(conversationId:force: true)` через новый `ConversationTitleGeneratorClient`.
- Пока генерация в полёте, `ChatListFeature` подсвечивает только те беседы, чьи `id` лежат в `regeneratingTitleIds`, но сам пункт меню блокируется глобально (disableAll), чтобы не запускать параллельные запросы и не перегружать локальный Ollama-инстанс.

## Тесты
- Unit-тесты на `ConversationTitleGenerator`:
  - с моками `messages`, `conversations`, `RealtimeEventEmitter`, `inferenceSessions`.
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

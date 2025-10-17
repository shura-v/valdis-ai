# Provider Refactor Plan

> Последнее обновление: 2025-10-17

## Цель
Перенести ответственность за работу с `RealtimeAgent` и локальными репозиториями из `ChatConversationService` в провайдеры, не ломая текущий UI и не переписывая серверные `RealtimeRoutes`.

## Этапы
1. **Введение `ServerBackedLLMProvider`.**
   - Создать реализацию, принимающую `RealtimeAgent`, `ConversationRepo`, `MessageRepo`, `EventEncoder`.
   - Переместить туда логику отправки `conversation.create`, `provider.response.create`, `conversation.subscribe`, `conversation.history.request`.
   - `ChatConversationService` должен зависеть от протокола `LLMProvider` (или временного расширенного протокола) и больше не знать про `RealtimeAgent` напрямую.

2. **Расширение протокола `LLMProvider`.**
   - Добавить методы подготовки беседы и доставки пользовательских сообщений (`prepareConversation`, `enqueueUserMessage`, `flushPendingMessages`).
   - Для локальных провайдеров эти методы могут быть no-op, но должны существовать для единообразия.
   - Обновить документацию и комментарии, чтобы новый контракт был очевиден.

3. **Буферизация и ack-координация внутри провайдера.**
   - Перенести из `ChatConversationService` управление очередями `pendingConversationCreations` и `outgoingMessageBuffer`.
   - Провайдер должен ждать `conversation.created` прежде чем слать `provider.response.create`, сохраняя текущее поведение первого сообщения.

4. **Переиспользуемый слой синхронизации для списка бесед.**
   - На первом шаге `ChatListService` остаётся как есть.
   - Параллельно спроектировать `ConversationDirectoryClient`, который оборачивает вызовы `conversation.list.*`, `conversation.rename`, `conversation.delete`.
   - После успешного выноса логики из `ChatConversationService` подключить `ChatListService` к новому клиенту. Это откроет путь к альтернативным реализациям (iCloud, peer-to-peer, оффлайн).

5. **Тесты и миграция.**
   - Обновить юнит-тесты `ChatConversationService`, подменяя провайдер моками.
   - Добавить тесты для `ServerBackedLLMProvider`, чтобы зафиксировать последовательность отправки событий и ожидание ack.
   - Провести smoke-тест UI: первое сообщение должно запускать инференс сразу после `conversation.created`.

## Нерешённые вопросы
- Как хранить выбор модели после разделения сервер/провайдер (нужны ли дополнительные сущности `ProviderSelection`).
- Каким образом локальные провайдеры будут сигнализировать серверу о своих возможностях (реестр, capability handshake и т.п.).


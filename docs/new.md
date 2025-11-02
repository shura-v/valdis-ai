# New Architecture (sync + inference)

## Modes

Система поддерживает ровно два режима работы:

## Conversation Authority:
- .remote - если текущий provider kind = .serverBacked
- .local - во всех остальных случаях 

1. local:
   - История локально
   - Инференс локально
   - Возможен локальный сервер (опционально)
   - Пока локальный сервер включён, UI продолжает обновлять selection даже при выборе LLM-провайдера с `kind == .serverBacked`,
     но Capability-слой обязан прервать фактическое использование такого провайдера: запрос не уходит в серверный рантайм,
     пользователю показывается ошибка конфигурации. Это исключает loopback и прокси-сценарии, не ломая управление selection.
   - Валидация заставляет любой локальный источник (UI, входящие WebSocket-события) обращаться к одному экземпляру `LocalMessageFacet`, чтобы избежать двойной обработки.

2. remote:
   - История на сервере (с зеркалом локально)
   - Инференс на сервере
   - Локальный сервер невозможен

## Inference

### Conversation Authority = .local

Сообщение может приходить:
- Из запущенного WS сервера (входящее событие conversation.items.create — содержит conversationId, messageId, модель, LLMParams и request_id)
- Из UI (сабмите формы) - указывается conversationId, messageId, текущая выбранная модель и параметры.

Id message генерится при сабмите формы (и является авторитетом для сервера).
Id новой conversation тоже на клиенте при сабмите и является авторитетом для сервера.

1. LocalMessageFacet получает промпт, conversationId, messageId, модель и параметры LLM.

try (optimistic):
2. Валидируем, что при активном локальном сервере выбранная модель **не** относится к `.serverBacked`; иначе возвращаем ошибку и
   просим пользователя сменить провайдера без попытки инференса.
3. Если conversationId удален, восстанавливаем (обновляем isDeleted -> false)
4. Если conversationId неизвестен
   - Создаем conversation
   - При первой записи беседы переводим её в streaming и рассылаем conversation.updated
5. Меняем стейт у conversation на .streaming, рассылаем conversation.updated
6. Пишем в MessageRepo с указанным messageId (upsert)
7. Оповещаем подписчиков conversation.item.added через локальный сервер (если запущен)
8. Запускаем `InferenceRunner` → прогоняет через LLM (onDevice / HTTP)
9. Если ок
   - пишем ответ ассистента в MessageRepo
   - раздаём подписчикам conversation.item.added (если запущен сервер)
   - меняем стейт у conversation на .idle
   - раздаем подписчикам conversation.updated (если запущен сервер)
catch:
   - меняем стейт у conversation на .error
   - раздаем conversation.updated state = .error (если запущен сервер)
   - на UI отображаем ошибку и возможность retry

### Conversation Authority = .remote

**Клиент:**
1. ServerBackedMessageFacet получает промпт, conversationId, messageId и текущую выбранную модель и параметры.
2. Если conversationId отсутствует в БД, создаем TempConversation
3. Ставим state = .sending у Conversation/TempConversation
4. Создаём TempMessage
5. Отправляем conversation.items.create (conversationId, messageId, текущую выбранную модель и параметры, request_id)
6. На conversation.updated промоутим TempConversation в Conversation (если он был создан), удаляем temp (не флагом, хард delete)
7. На conversation.item.added/conversation.item.updated промоутим TempMessage в Message, удаляем temp (не флагом, хард delete)
8. Если получаем error с сервера, на UI отображаем ошибку, Temp НЕ удаляются, остаются для будущей реализации retry

## History Sync

> **Контекст**: см. [Modes](##modes) — синхронизация работает только в server-backed режиме.

### Подключение
Открыли WS → сразу получаем **все** live-события:
- MessageCreated/Updated/Deleted
- ConversationCreated/Updated/Deleted

### Conversations
1. После подключения: `ConversationListRequest { requestID }`
2. Ответ: `ConversationListResponse { conversations: [ConversationSnapshot] }`
3. Upsert по `updatedAt`
4. Последующие изменения из live → тоже upsert

**Создание/возрождение беседы**
- Отдельной команды `conversation.create` больше нет.
- Клиент шлёт `conversation.items.create` сразу после пользовательского сообщения (UI и WebSocket-источники используют один канал команд, обязательный `request_id`).
- Если сервер не находит запись, он делает upsert: восстанавливает беседу из payload и продолжает обработку.
- Если беседа помечена как удалённая → сервер отвечает ошибкой, клиент отменяет локальные temp-сообщения и показывает фейл.

### HistoryState
```swift
@Model
final class HistoryState {
    var conversationId: UUID
    var lastSyncAt: Date  // UTC(0) initially
}
```
Одна запись на беседу, хранится в SwiftData.

### Синк истории по беседе

**Старт синка:**
1. Пользователь открыл беседу → читаем `HistoryState.lastSyncAt`
2. Отправляем:
```
HistorySyncRequest {
    requestID: UUID()
    conversationId: UUID
    lastSyncAt: <из HistoryState>
    messages: [MessageSnapshot]  // локальные изменения, можно пусто
    // Под «локальными» понимаем не только TempMessage, но и durable-сообщения
    // клиента, которые по какой-либо причине ещё не известны текущему
    // server-backed endpoint (например, были созданы при работе с другим
    // сервером или в офлайне). Клиент обязан сериализовать их в `MessageSnapshot`
    // и передать в HistorySyncRequest, чтобы сервер смог выполнить upsert.
}
```
Если на сервере этой беседы ещё нет, сервер делает upsert по тем же правилам (по updatedAt).
3. Ставим флаг: `historySyncInProgress[conversationId] = true`

**Во время синка:**
- Юзер пишет → создаём `TempMessage` (финальный id, UI показывает, **НЕ** отправляем на основной сервер, **НЕ** durable)
  > См. [Inference](##inference) — в server-backed режиме TempMessage используется до получения live event
- Сервер шлёт live → **сразу** upsert в durable (сравниваем `updatedAt`, не перезаписываем свежие) → раздаём через локальный сервер, не меняем lastSyncAt

**Когда пришёл ответ:**
```
HistorySyncResponse {
    requestID: UUID
    lastSyncAt: Date
    messages: [MessageSnapshot]
}
```
1. Upsert всех messages (батчем, "пишем только если `incoming.updatedAt` новее")
2. Отправляем все `TempMessage` по этой беседе на основной сервер
3. Обновляем `HistoryState.lastSyncAt = response.lastSyncAt`
4. Сбрасываем: `historySyncInProgress[conversationId] = false`

**Обновление lastSyncAt:**
- Происходит только по активной беседе
- Только после завершения синка
- Берётся `message.updatedAt` из messageCreated/Updated/Deleted

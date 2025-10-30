# New Architecture (sync + inference)

## Modes

Система поддерживает ровно два режима работы:

1. **НЕ serverBacked** (kind != .serverBacked):
   - История локально
   - Инференс НЕ на основном сервере (может быть onDevice, HTTP к локальному серверу, HTTP к внешнему API)

2. **Server-backed** (kind == .serverBacked):
   - История на сервере (с зеркалом локально)
   - Инференс на сервере
   - Всегда через WebSocket

**Важно**: смешанные режимы (любой инференс + удалённая история на основном сервере) не поддерживаются — сервер должен видеть все сообщения для синхронизации истории.

**Локальный сервер**:
- Опционален в обоих режимах
- Если запущен → **раздаёт** все durable события своим клиентам **независимо от режима**
- Temp действия НЕ раздаются
- Пока локальный сервер включён, LLM-провайдеры с `kind == .serverBacked` недоступны — это исключает loopback и прокси-сценарии.
- Валидация заставляет любой локальный источник (UI, входящие WebSocket-события) обращаться к одному экземпляру `LocalMessageFacet`, чтобы избежать двойной обработки.

---

## Inference

### НЕ serverBacked режим
- `LocalMessageFacet` получает текст → **сразу** пишет в `MessageRepo` (durable)
- **Раздаёт** через локальный сервер (если запущен)
- Запускает `InferenceRunner` → прогоняет через LLM (onDevice / HTTP) → возвращает ответ
- Фасет пишет ответ ассистента в `MessageRepo` (durable)
- **Раздаёт** ответ через локальный сервер (если запущен)

### Server-backed режим

**Клиент:**
- `ServerBackedMessageFacet` получает текст → создаёт `TempMessage` для UI (НЕ durable, НЕ раздаётся)
- Отправляет команду `message.create` по WebSocket на основной сервер
- Получает live event → пишет в `MessageRepo` (durable) → удаляет `TempMessage`
- **Раздаёт** через локальный сервер (если запущен)

**Сервер:**
- Получает команду → запускает свой `MessageFacet`

### State management
- Перед инференсом: `Conversation.state = .streaming`
- После инференса: `Conversation.state = .idle` или `.error`
- State изменения тоже durable → раздаются через локальный сервер (если запущен)

---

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
- Клиент шлёт `message.create` сразу после пользовательского сообщения (UI и WebSocket-источники используют один канал команд).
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
    lastSyncAt: <из HistoryState>
    messages: [MessageSnapshot]  // локальные изменения, можно пусто
}
```
Если на сервере этой беседы ещё нет, сервер делает upsert по тем же правилам (по updatedAt).
3. Ставим флаг: `historySyncInProgress[conversationId] = true`

**Во время синка:**
- Юзер пишет → создаём `TempMessage` (финальный id, UI показывает, **НЕ** отправляем на основной сервер, **НЕ** durable, **НЕ** раздаём через локальный сервер)
  > См. [Inference](##inference) — в server-backed режиме TempMessage используется до получения live event
- Сервер шлёт live → **сразу** upsert в durable (сравниваем `updatedAt`, не перезаписываем свежие) → раздаём через локальный сервер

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

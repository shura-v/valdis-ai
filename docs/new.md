# New Architecture (sync + inference)

## Overview
- Два режима работы (`ConversationAuthority` = `.local` | `.remote`) определяют, где выполняются история и инференс.
- Локальный режим полностью изолирован от серверного рантайма и опирается на один `LocalMessageFacet`.
- Удалённый режим опирается на server-backed capability-сессии и разделяет durable history и командный канал.
- Инварианты истории описаны в `docs/tasks/done/history-migration.md`; этот документ фиксирует надсистемный контракт для sync + inference.

## Modes & Conversation Authority
- `.remote` — активный провайдер с `provider.kind == .serverBacked`.
- `.local` — любые другие провайдеры, включая on-device и локальный сервер.

### `.local` authority
- История и инференс целиком локальные.
- Допускается вспомогательный локальный сервер, но все входящие события должны заходить через `LocalMessageFacet`.
- UI может продолжать выбирать server-backed провайдер, но capability-слой обязан прервать фактическое использование (ошибка конфигурации вместо попытки запроса).
- Любой источник (UI, WebSocket, dev-инструменты) обязан обращаться к единственному локальному раннеру, чтобы исключить дублирование.

### `.remote` authority
- История управляется сервером, локально поддерживается зеркало (durable storage + temp-hранилище).
- Инференс запускается через server-backed capability, локальный сервер отключён.
- Команды (`conversation.items.create`) и history-sync живут в разных потоках; смешивать сообщения запрещено.

- `conversationId`, `message_id` (идентификатор пользовательского сообщения) и `response_id` (идентификатор ответа ассистента) генерируются на клиенте и контролируют корреляцию операций до финального подтверждения.
- Temp-записи удаляются хард-делитом в момент подтверждения; soft-delete не используется.
- `HistoryState.lastSyncAt` отражает только подтверждённые сервером данные и обновляется после успешного sync цикла.

## Inference Flows

### `.local` authority
1. Источник (UI или локальный сервер) передаёт промпт в `LocalMessageFacet` вместе с `conversationId`, `message_id` (клиентский идентификатор пользовательского сообщения), `response_id` и выбранной моделью/параметрами.
   - `response_id` нужен раннеру, чтобы управлять отменами/повторами, пока ответ не подтверждён сервером.
2. Валидируем выбор модели: при активном локальном сервере нельзя использовать `.serverBacked` — сразу возвращаем ошибку без запроса.
3. Если беседа была удалена, снимаем флаг `isDeleted`; при отсутствии записи создаём её и переводим в `streaming`, рассылая `conversation.updated`.
4. Помечаем беседу `state = .streaming`, сохраняем сообщение в `MessageRepo` (upsert) и пробрасываем `conversation.item.added` подписчикам (через локальный сервер, если он запущен).
5. `InferenceRunner` выполняет запрос (on-device или HTTP). На успехе пишем ответ ассистента, рассылаем live-события и переводим беседу в `.idle`.
6. На ошибке фиксируем `state = .error`, пушим `conversation.updated` и уведомляем UI о возможности retry.

### `.remote` authority
1. `ServerBackedMessageFacet` получает промпт, `conversationId`, `message_id`, `response_id`, выбранную модель и параметры.
2. При отсутствии записи создаём `TempConversation`, оставляем `state = .idle` (legacy `.sending` больше не используется) и создаём `TempMessage`.
3. Отправляем `conversation.items.create` с обязательным `request_id`, данными сообщения, `conversationId` и `message_id`. В payload добавляем `create_response` — envelope с `response_id`, `reply_to`, `model`, `params`.
- `message_id` — клиентский идентификатор пользовательского сообщения, по которому промоутится temp-запись.
- `create_response.response_id` генерируется на клиенте и живёт, пока ответ не подтверждён; он используется для отмен/повторов.
- `create_response.reply_to` содержит тот же `message_id`, чтобы сервер сопоставил ответ и исходное сообщение.
4. Сервер читает `create_response`, сразу запускает inference и по-прежнему использует live-события `conversation.response.*` для статуса. Команда `response.create` остаётся в контракте, но клиентами больше не отправляется, чтобы избежать гонок между двумя событиями.
5. На `conversation.updated` промоутим `TempConversation` в основную запись и удаляем temp-хранилище (хард delete).
6. На `conversation.item.added`/`updated` промоутим `TempMessage` и тоже удаляем temp.
7. Ошибка сервера оставляет Temp-записи для повторной отправки и рисует ошибку в UI; никаких авто-ретраев вне отдельного раннера.

For history-sync internals see `docs/architecture/history.md`; that document now hosts the authoritative contract.

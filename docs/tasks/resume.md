# Server-backed resume cleanup

## Current gaps

- `ChatConversationFeature.resumeResponseAfterHistoryIfNeeded` по-прежнему пересобирает хвост user-сообщений и вызывает `serverBackedMessageFacet.submit`, что повторно отправляет `conversation.items.create`.
- `ConversationResponseCreateEvent.reply_to` нужно оставить в схеме, но все текущие клиенты должны перестать заполнять его: это поле пригодится только для будущего "manual retry".

## Desired outcome

1. `ConversationResponseCreateEvent.reply_to` становится optional, и **все текущие call sites** (stage/submit/resume) передают `nil`. Любая попытка заполнить поле должна быть удалена; позднее его задействуем только для ручных повторов.
2. Автовозобновление после history sync (и любые краш-резюмы) отправляет `conversation.response.create` без `items`, вместо пересборки сообщений (`trailingUserItems` удаляется как использование, так и сама функция).
3. `ServerBackedMessageFacet`/`ChatClient` получают явный API для `response.create`, чтобы резюм-протокол не проходил через `submit` и не требовал `items`.
4. Локальные `.streaming` после рестарта остаются `.error("Unfinished response")` до следующего user input, server-backed резюм не переотправляет текст.

## Follow-ups

- После внедрения стоит покрыть тестами сценарий «Mac + iPhone подключены», чтобы оба клиента отправили не больше одного `conversation.response.create`.
- Ручной retry появится основан на этом же API (тогда и начнём использовать `reply_to`).

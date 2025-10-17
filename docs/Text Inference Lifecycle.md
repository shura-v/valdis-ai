# Text Inference Lifecycle

## Provider-Orchestrated Responsibilities
- **ConversationRepo / MessageRepo access** sits inside the active `LLMProvider`. UI services (например, `ChatConversationService`) передают провайдеру факт ввода, а тот уже решает, какие записи создать или обновить.
- **Realtime transport** (например, `RealtimeAgent`) — это зависимость провайдера, а не UI. Провайдер решает, нужно ли и когда послать `conversation.create`, `conversation.message.create` или `provider.response.create`.
- **Inference policy** включается провайдером в каждое исходящее событие (`conversation.create`, `conversation.message.create`, `provider.response.create`). Именно провайдер выбирает, кто выполнит вычисление (`remote`/`client`) и синхронизирует это с локальной БД.
- **Buffered retries** находятся под контролем провайдера: пока нет ack от сервера, сообщения остаются в буфере провайдера и не покидают устройство.

## Conversation Creation Flow
1. The provider ensures a conversation exists before sending any inference requests on behalf of the UI service.
   - When starting a brand-new thread, the provider generates a `conversation_id`, immediately persists a local `Conversation` row with `state = .sending`, and marks it as the current conversation via `ConversationRepo`. This keeps the chat list in sync while the network request is pending.
   - The first user message is persisted locally (via `MessageRepo`) with a provisional sequence (`seq = 0`) and buffered for future inference. Subsequent user inputs are appended to the same buffer while the conversation is pending.
   - After the local writes succeed, the provider emits a `ConversationCreateEvent` with the generated `conversation_id` and, если используется разделение ролей, указывает целевую `inference_policy` (например, `client` для локального запуска или `remote` для делегирования серверу). Если провайдер полностью локальный, событие может не отправляться вовсе.
   - While waiting for `conversation.created`, any buffered user input stays client-side. The provider **does not** emit `ProviderResponseCreateEvent` for the pending conversation yet.
2. When the server acknowledges the creation via `conversation.created`:
   - The provider removes the `conversation_id` from the pending set and persists the authoritative conversation payload from the event (timestamps, title updates, etc.).
   - It resubscribes to the conversation stream if needed and flushes the buffered user messages, emitting a `ProviderResponseCreateEvent` with the same ordered payload (и той же `inference_policy`).
3. For existing threads, the provider reuses the known `conversation_id`, resubscribes if necessary, и сразу переходит к стандартному inference flow.

## Standard Inference Flow
1. For an already acknowledged conversation, the provider:
   - Persists the outgoing user message locally (with `role = user`) through `MessageRepo`.
   - Sets the conversation's `state = .sending` in the local store (via `ConversationRepo`).
   - Buffers the message for transport and immediately emits `ProviderResponseCreateEvent` (including the required `conversation_id`, `model`, optional `params`, **and** the inference policy flag if the transport differentiates between `remote` and `client` execution). Если провайдер полностью локальный, он запускает инференс напрямую и минует сетевой транспорт.
2. The server (если он участвует) deduplicates message payloads against storage:
   - For previously seen message IDs, it emits `conversation.message.ignored`.
   - For new user messages, it persists them with `role = user` and emits `conversation.message.created` (this happens regardless of the later inference outcome).
3. If the deduplication phase yields no new messages and the request is not marked as a retry with an empty `messages` array, the server stops further processing. Any already-running inference continues unaffected.
4. Otherwise, if `activeInferenceId[conversationId]` exists, the server initiates background cancellation of that inference while continuing the new request.
5. The server assigns a fresh `activeInferenceId[conversationId]` for the conversation, updates `conversation.state = .streaming`, and broadcasts the corresponding `conversation.updated` event.
6. The provider (через `ConversationRepo`) updates the corresponding conversation state to `.streaming` in the local database. UI реагирует на обновление, показывая "Streaming…" в composer footer.
7. The server invokes `GraphRunner` with `conversationId` and the new `activeInferenceId[conversationId]`. The runner loads the latest ten conversation messages across both roles from storage for inference.
8. The system enforces a two-minute inference timeout; on failure it persists the error via `Conversation.state = .error(message)`.
9. Upon completion, the server verifies that the result `inferenceId` matches `activeInferenceId[conversationId]`:
    - **If NO MATCH** → it drops the output and exits (a newer inference is already running and will manage state).
    - **If MATCH** → it continues to the success/error handling below.
    - If the response is empty (after trimming), the server treats it as an error with message "Empty response".
10. On inference error (including timeout):
    - Update `conversation.state = .error(message)` (the provider mirrors this in the local store via `ConversationRepo`) and use the timeout message "Valdis response timed out." when applicable.
    - Broadcast `conversation.updated` with the error payload.
    - Clear `activeInferenceId[conversationId]`.
    - The conversation remains in the error state until the user sends new input.
11. On inference success:
    - Persist the assistant response (`role = assistant`).
    - Emit `conversation.message.created` for the assistant message.
    - Update `conversation.state = .idle` (the provider mirrors the state update locally).
    - Broadcast `conversation.updated`.
    - Clear `activeInferenceId[conversationId]`.

## Retry Handling
- A user-initiated retry sends another `ProviderResponseCreateEvent` with the same `conversation_id` and an intentionally empty `messages` array to signal a replay of the last exchange.
- The provider still transitions the local `Conversation.state` to `.sending`, which flows into the standard inference steps.
- During the deduplication check (Standard Flow step 3), the server recognizes the empty `messages` array as a retry signal and continues processing even though no new user messages were persisted.
- If an earlier inference is still running, the retry request triggers the cancellation path described in Standard Flow step 4, ensuring the old inference is stopped before the new run proceeds.
- The remaining steps (assignment of a new `activeInferenceId`, state broadcasts, inference execution, and success/error handling) follow the same sequence as a normal request.

# Text Inference Lifecycle

1. Client ensures a conversation exists. When starting a new thread it emits `ConversationCreateEvent` with a client-generated `conversation_id` and waits for the matching `conversation.created`.
2. Client sends `ProviderResponseCreateEvent` (with required `conversation_id`, `model`, and optional `params`) and immediately sets the active conversation's `ConversationSummary.state = .sending`.
3. Server builds two lists:
    - for existing message IDs in database emits `conversation.message.ignored`
    - for new messages persists user messages with role = user, emits `conversation.message.created` in a loop (regardless of outcome of the inference)
4. Если после обработки не появилось новых сообщений (все пэйлоады уже существовали) и это не retry-запрос с пустым `messages` → сервер завершает обработку (если инференс уже активен — он продолжает работать как есть).
5. Иначе: если `activeInferenceId[conversationId]` exists → cancel в фоне и продолжаем
6. Server assigns a fresh `activeInferenceId[conversationId]` for that conversation.
7. Server broadcasts `conversation.updated { conversationId, state: .streaming }` to every subscriber.
8. Client updates the relevant `ConversationSummary` to `.streaming` and displays "Streaming…" in the composer footer.
9. Server invokes `GraphRunner` with `conversationId` and `activeInferenceId[conversationId]`. The runner loads the latest ten conversation messages across both roles from storage for inference.
10. Enforce a two-minute inference timeout; on failure persist the error via `Conversation.state = .error(message)`.
11. On completion, verify result `inferenceId` matches `activeInferenceId[conversationId]`:
    - **If NO MATCH** → drop output and exit (new inference is already running, let it manage state)
    - **If MATCH** → proceed to 12/13
    - If response is empty (trimmed), treat as error (message: "Empty response").
12. On inference error (or two-minute timeout):
    - Update `conversation.state = .error(message)`, timeout message: "Valdis response timed out."
    - Broadcast `conversation.updated` with error
    - Clear `activeInferenceId[conversationId]`
    - Conversation remains in error state until user sends new input
13. On success:
    - Persist assistant response (`role = assistant`)
    - Emit `conversation.message.created`
    - Update `conversation.state = .idle`
    - Broadcast `conversation.updated`
    - Clear `activeInferenceId[conversationId]`

# Text Inference Lifecycle

1. Client sends `MessagesSendEvent` and immediately sets the active conversation's `ConversationSummary.state = .sending`.
2. Server builds two lists:
    - for existing message IDs in database emits `message.ignored`
    - for new messages persists user messages with role = user, emits `message.created` in a loop (regardless of outcome of the inference)
3. Если новых сообщений пусто И `activeInferenceId[conversationId]` (мапка на инстансе в памяти) exists → exit
4. Иначе: если `activeInferenceId[conversationId]` exists → cancel в фоне и продолжаем
5. Server assigns a fresh `activeInferenceId[conversationId]` for that conversation.
6. Server broadcasts `conversation.updated { conversationId, state: .streaming }` to every subscriber.
7. Client updates the relevant `ConversationSummary` to `.streaming` and displays "Streaming…" in the composer footer.
8. Server invokes `GraphRunner` with `conversationId` and `activeInferenceId[conversationId]`. The runner loads the latest ten conversation messages across both roles from storage for inference.
9. Enforce a two-minute inference timeout; on failure persist the error via `Conversation.state = .error(message)`.
10. On completion, verify result `inferenceId` matches `activeInferenceId[conversationId]`:
    - **If NO MATCH** → drop output and exit (new inference is already running, let it manage state)
    - **If MATCH** → proceed to 11/12
    - If response is empty (trimmed), treat as error (message: "Empty response").
11. On inference error (or two-minute timeout):
    - Update `conversation.state = .error(message)`, timeout message: "Valdis response timed out."
    - Broadcast `conversation.updated` with error
    - Clear `activeInferenceId[conversationId]`
    - Conversation remains in error state until user sends new input
12. On success:
    - Persist assistant response (`role = assistant`)
    - Emit `message.created`
    - Update `conversation.state = .idle`
    - Broadcast `conversation.updated`
    - Clear `activeInferenceId[conversationId]`

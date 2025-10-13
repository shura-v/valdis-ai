# Text Inference Lifecycle

## Conversation Creation
1. The client ensures a conversation exists before sending any inference requests.
   - When starting a brand-new thread, the client emits `ConversationCreateEvent` with a client-generated `conversation_id`.
   - The client waits for the corresponding `conversation.created` event, which confirms that the server persisted the new conversation and initialized its `ConversationSummary.state = .idle`.
   - While waiting for `conversation.created`, any user input is buffered client-side. If the user sends multiple messages before the server acknowledges the conversation, those inputs are queued and delivered in order once the conversation exists.
   - The client only begins emitting `ProviderResponseCreateEvent` after the acknowledgment arrives; the server will reject inference requests that reference a non-existent conversation.
2. For existing threads, the client reuses the known `conversation_id`, subscribes to updates, and proceeds directly to the inference flow.

## Standard Inference Flow
1. The client emits `ProviderResponseCreateEvent` (including the required `conversation_id`, `model`, and any optional `params`) and immediately updates the active conversation's `ConversationSummary.state = .sending`.
2. The server deduplicates message payloads against storage:
   - For previously seen message IDs, it emits `conversation.message.ignored`.
   - For new user messages, it persists them with `role = user` and emits `conversation.message.created` (this happens regardless of the later inference outcome).
3. If the deduplication phase yields no new messages and the request is not marked as a retry with an empty `messages` array, the server stops further processing. Any already-running inference continues unaffected.
4. Otherwise, if `activeInferenceId[conversationId]` exists, the server initiates background cancellation of that inference while continuing the new request.
5. The server assigns a fresh `activeInferenceId[conversationId]` for the conversation, updates `conversation.state = .streaming`, and broadcasts the corresponding `conversation.updated` event.
6. The client updates the corresponding `ConversationSummary` to `.streaming` and surfaces a "Streaming…" indicator in the composer footer.
7. The server invokes `GraphRunner` with `conversationId` and the new `activeInferenceId[conversationId]`. The runner loads the latest ten conversation messages across both roles from storage for inference.
8. The system enforces a two-minute inference timeout; on failure it persists the error via `Conversation.state = .error(message)`.
9. Upon completion, the server verifies that the result `inferenceId` matches `activeInferenceId[conversationId]`:
    - **If NO MATCH** → it drops the output and exits (a newer inference is already running and will manage state).
    - **If MATCH** → it continues to the success/error handling below.
    - If the response is empty (after trimming), the server treats it as an error with message "Empty response".
10. On inference error (including timeout):
    - Update `conversation.state = .error(message)` and use the timeout message "Valdis response timed out." when applicable.
    - Broadcast `conversation.updated` with the error payload.
    - Clear `activeInferenceId[conversationId]`.
    - The conversation remains in the error state until the user sends new input.
11. On inference success:
    - Persist the assistant response (`role = assistant`).
    - Emit `conversation.message.created` for the assistant message.
    - Update `conversation.state = .idle`.
    - Broadcast `conversation.updated`.
    - Clear `activeInferenceId[conversationId]`.

## Retry Handling
- A user-initiated retry sends another `ProviderResponseCreateEvent` with the same `conversation_id` and an intentionally empty `messages` array to signal a replay of the last exchange.
- The client still transitions the local `ConversationSummary.state` to `.sending`, which flows into the standard inference steps.
- During the deduplication check (Standard Flow step 3), the server recognizes the empty `messages` array as a retry signal and continues processing even though no new user messages were persisted.
- If an earlier inference is still running, the retry request triggers the cancellation path described in Standard Flow step 4, ensuring the old inference is stopped before the new run proceeds.
- The remaining steps (assignment of a new `activeInferenceId`, state broadcasts, inference execution, and success/error handling) follow the same sequence as a normal request.

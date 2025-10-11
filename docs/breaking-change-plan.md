# Breaking Change Migration Plan

This document captures the concrete work required for the realtime assistant breaking change. It should be used by both client
and server engineers to coordinate the release.

## Event updates
- Replace the legacy `message.send` event with the plural `messages.send` event that batches `{text, id}` payloads and enforces
  first-write-wins semantics.
- Implement the new `MessagesSendEvent` shape:
  ```swift
  struct MessagesSendEvent: RealtimeEvent {
      static let eventType = RealtimeEventType.messagesSend
      let conversation_id: UUID?
      let messages: [{ text, id }]
  }
  ```
- When `conversation_id` is missing, create a new conversation server-side, emit `conversation.created` to every subscriber, and
  return the new identifier only to the initiator via the ack. The initiator must update `AssistantService.currentConversationId`
  from the ack before sending more events.
- For existing conversations, keep the send button active regardless of connectivity. Only disable it while waiting for the ack
  that returns the identifier for a newly created conversation.
- Filter out empty trimmed message texts before emitting the event; the resulting `messages` array must never be empty.

## Model updates
- `Message`
  - Remove all legacy state tracking.
  - Add `seq: Int` for deterministic ordering and to replace any `lastMessageId` usage.
- `Conversation`
  - Introduce a `state` field with three possible values: `idle`, `streaming`, `error(message)`.
- `ConversationSummary`
  - Track the UI state via `idle`, `sending`, `streaming`, `error(message)`.
  - Update the composer/status UI to derive the inference state from `Conversation`/`ConversationSummary.state` instead of the
    last message.
- `AssistantService.State`
  - Restrict to `idle`, `loading` (history load), and `error` (history load failure). The history loading indicator logic remains
    unchanged.

## API and persistence changes
- Rewrite the history endpoint to accept `since_seq` (dropping any `created` based pagination) and rely on client-side sorting by
  `seq` only when loading history.
- Delete cancel/retry flows in both backend logic and UI. The send button remains active even without realtime connectivity; the
  client must buffer unsent user messages (those lacking a `message.created` ack) and re-send them once the connection is
  restored using the *same* client-generated `message.id` values (first-write-wins/idempotent resend).
- Enforce a two-minute inference timeout; on failure persist the error via `Conversation.state = .error(message)`.
- Remove all superseded events/entities—no backwards compatibility is required.

## Inference lifecycle (first-write-wins)
1. Client sends `MessagesSendEvent` and immediately sets the active conversation's `ConversationSummary.state = .sending`.
2. Server builds the list of new messages from the event (filtering out any IDs already in the database). If the list is empty
   **and** `currentInferenceId` is set, drop the event and return ("drop, exit").
3. If `currentInferenceId` exists, the server in the background sends a cancel request to `LLMFacade` using that identifier
   (without waiting for the response) and emits `conversation.updated { conversationId, state: .idle }`.
4. Server assigns a fresh `currentInferenceId`.
5. Server broadcasts `conversation.updated { conversationId, state: .streaming }` to every subscriber.
6. Client updates the relevant `ConversationSummary` to `.streaming` and displays "Streaming…" in the composer footer.
7. Server persists the user's messages with `role = user` and emits `message.created` for each (no message-level state or
   placeholder updates).
8. Server invokes `GraphRunner` with only `conversationId` and `currentInferenceId`. The runner loads the latest ten
   conversation messages across both roles from storage for inference.
9. On completion, the server verifies the result still matches `currentInferenceId`. If it does not, drop the output and exit;
   when doing so, ensure the conversation is returned to `state: .idle` if no newer inference remains in-flight so the UI does not
   remain stuck in the streaming state.
10. On inference error, update the conversation to `state: .error(message)` and broadcast `conversation.updated` with the
    error (the conversation stays in the error state until the user sends new input).
11. On success, persist the assistant response (`role = assistant`), emit `message.created` for it, and broadcast
    `conversation.updated { conversationId, state: .idle }` so the UI exits streaming mode.
12. After the terminal state has been communicated (idle or error), finalize by setting `currentInferenceId = nil`.

Each item above should be tracked as a dedicated sub-task so the team can implement, test, and review the changes incrementally.

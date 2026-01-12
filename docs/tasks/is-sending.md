# isSending stuck on server-backed send

## Goal
Stop the “Sending…” status from sticking after a server-backed send on iOS; the flag should clear when the server echoes the same message ID and reset appropriately on conversation changes.

## Constraints
- Single inference per conversation; track at most one pending sent message ID (no queues/maps).
- `isSending` resets when switching/deselecting a conversation.
- When a new conversation is created from `nil -> new id`, keep `isSending` until the echoed `conversation.item.created` with the same message ID arrives.
- Only the server-backed path on iOS is affected; local providers keep existing behavior.

## Plan
- [ ] State: add a single `pendingSentMessageID` (or equivalent) set alongside `isSending = true` in `_sendTextValidated` for remote providers, including the freshly created conversation ID case.
- [ ] Reset: clear `pendingSentMessageID` and `isSending` on conversation switch/deselect and on send/setup failure paths (existing error sites already clear `isSending`).
- [ ] Ack handling: on `sessionEvent.conversationItemAdded` for the active conversation, if `item.messageID` matches the pending ID, clear `isSending` and the pending ID.
- [ ] Ensure we do not clear `isSending` on unrelated events (`response*`, history sync) so the indicator only drops on the authoritative echo.
- [ ] Tests: add happy-path coverage where `conversation.item.created` with the same ID clears `isSending`, plus coverage for reset on conversation change and the `nil -> new id` creation path retaining `isSending` until the echo.

# Local conversation events when server is running

## Goal
Ensure local conversation deletes and renames are broadcast to websocket clients when the local realtime server is running, even if no LLM provider/session is configured.

## Scope
- Local providers (conversationAuthority = .local): deleting or renaming a conversation from the Mac UI must emit `conversation.deleted` / `conversation.updated` over the local websocket, same way `LocalMessageFacet` broadcasts local message events.
- Do not require an LLM session for these operations; fall back to direct storage mutations plus broadcast when server is up.
- Keep server-backed flow unchanged (still goes through the facet/transport).

## Notes
- Match LocalMessageFacet behavior: local actions should update storage and fan out to all connected websocket clients hosted on the Mac.
- Confirm subscriptions are cleared on delete and title changes propagate to remote UI.

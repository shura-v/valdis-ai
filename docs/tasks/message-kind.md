## Message kind plumbing

- [x] Add `kind` to `MessageDTO` (encode/decode, init from snapshot/toSnapshot) with default `.chat`.
- [x] Thread `kind` through outbound events (`ConversationItemAddedEvent`, `ConversationItemUpdatedEvent`, history sync payloads) with default `.chat` for legacy data.
- [x] Add `kind` to inbound payloads where messages are created (`ConversationItemsCreateEvent.Item`) with default `.chat`.
- [x] Update message builders/handlers (runner, facets, repos) to read/write `kind`; default `.chat` when absent.
- [x] Filter UI rendering to only `kind == .chat` (conversation lists/views) and ensure decode defaults prevent crashes.
- [x] Keep `TempMessage` without `kind`; promotion sets `kind = .chat` when persisting durable messages.

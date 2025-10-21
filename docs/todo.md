# TODO

- В сообщении показывать использованную модель (info кнопка)
- Кнопка форса инференса для любого сообщения
- Кнопка редактирования сообщения - тоже форс

## acquireCurrentLLM

Молча выход? Без логов?

```
guard let provider = try? makeLLMProvider(for: inst) else { return nil }
```

## Chat TCA migration – Phase 3 prep

- **Phase 3a – Chat list effects + state parity**
  - [ ] Port conversation list load/reload/timeout flows into `ChatListFeature`, reusing `CancelID.listRequest` semantics from
        `docs/architecture.md` to cancel duplicate loads and disconnect-driven refreshes.
  - [ ] Move rename/delete intents behind reducer actions and verify fire-and-forget behaviour via `ChatWorkflowClient` façade
        calls.
  - [ ] Land `ChatListFeatureTests` that cover duplicate load cancellation, timeout expiry, and realtime directory event
        handling with deterministic clients.
- **Phase 3b – Conversation lifecycle & workflow submission**
  - [ ] Move conversation selection, history replay, buffered message flushing, and workflow submission into
        `ChatConversationFeature`, mapping the existing cancel IDs to reducer effects as outlined in `docs/architecture.md`.
  - [ ] Replace direct storage mutations with `ConversationsClient` / `MessagesClient` calls and route workflow submission
        through `ChatWorkflowClient.providerSessions()`.
  - [ ] Extend `ChatConversationFeatureTests` to validate creation acknowledgement, history replay gating, buffered flush
        after history, disconnect recovery, and workflow retry semantics.
- **Phase 3c – Shared façade reuse & integration harness**
  - [x] Compose `ChatRootFeature` to inject shared façade dependencies so list + conversation reducers reuse negotiated
        sessions when possible.
  - [x] Build an integration harness in `ValdisTests/Chat/` with in-memory clients that replay bootstrap, concurrent refresh,
        and workflow connectivity scenarios.
  - [x] Assert provider-switch cancellation and teardown behaviour to enforce the lifecycle rules from `docs/architecture.md`.


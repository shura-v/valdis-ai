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

- [ ] Port conversation list load/reload/timeout flows into `ChatListFeature`, reusing `CancelID.listRequest` semantics from
      `docs/architecture.md` to cancel duplicate loads and disconnect-driven refreshes.
- [ ] Move conversation selection, history replay, buffered message flushing, and workflow submission into
      `ChatConversationFeature`, mapping the existing cancel IDs to reducer effects as outlined in `docs/architecture.md`.
- [ ] Add deterministic `TestStore` coverage for both reducers plus an integration harness that replays realtime message
      acknowledgements, ensuring cancellation and façade reuse follow the lifecycle contract from `docs/architecture.md`.


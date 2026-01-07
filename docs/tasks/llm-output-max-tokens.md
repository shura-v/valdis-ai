## LLM output max tokens control

- Add a dedicated `maxOutputTokens` (or similar) field to `LLMParams` (separate from `contextBudgetTokens`, which is only for history trimming).
- Wire UI controls per provider to set/send this field:
  - Ollama (`/api/chat`): use `options.num_predict`.
  - OpenAI-compatible: Chat Completions → `max_completion_tokens` (fallback `max_tokens`); Responses API → `max_output_tokens`.
  - Anthropic (Claude): `max_tokens`.
- Do not reuse `contextBudgetTokens` for request limits; keep it internal to trimming.
- Add a dedicated UI control (analogous to `ContextBudgetControl`, but for output tokens) with its own copy/layout.
- UI/value constraints: min 256, default 1024, max = `min(2048, contextBudgetTokens - 256)`, step 256.
- Update setup forms, request builders, and tests to cover the new param per provider.

## Prompt builder cleanup & capability-specific formatting

### Summary
- Legacy `LocalPromptBuilder` and “history as concatenated strings” were removed; `LocalMessageFacet` now just forwards `[MessageSnapshot]` history plus the trimmed user utterance that kicked off the response.
- `InferenceRequest`/`LlmInferenceRequest` keep carrying that history; capabilities are responsible for formatting it.
- A tiny `LlmPromptBuilder` protocol + `OllamaPromptBuilder` implementation converts snapshots (obeying `LLMParams.maxContextMessages`) into Ollama chat messages.
- `OllamaLlmCapability` serializes `{model, messages, stream:false}` payloads from those messages and logs the raw JSON right before POSTing `/api/chat`.

### Notes
1. Local facets/tests were updated to assert on `history` instead of joined prompt strings; no more logging at the facet level.
2. Capability-level logging now shows the exact JSON body, so debugging doesn’t require local instrumentation.

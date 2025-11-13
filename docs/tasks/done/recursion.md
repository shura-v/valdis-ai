## Server-backed recursion fix plan

Goal: stop the infinite `conversation.list.request` / `provider.tags.request` loops that appear right after a server-backed provider connects.

1. **Transport events**
   - Update `CapabilitySessionRegistry.handleTransportEvent` to ignore `.message` events (only `.connected`, `.disconnected`, `.failure` mutate `SessionState`).
   - Add regression coverage in `CapabilitySessionRegistryTests` so `.message` does not emit new `SessionState`s, while `.connected` still clears `failure`.

2. **Inventory source of truth**
   - Feed handshake results into `SessionState.inventory`:
     - LLM: map `session.listModels` result to `[CapabilityInventoryItem.llmModel]`.
     - STT: wait for model-support response and map to `.sttModel`.
     - TTS: wait for voice-list response and map to `.ttsVoice`.
   - Update setup reducers (`LLMSelectionFeature`, `WhisperSelectionFeature`, `TTSSelectionFeature`) to consume the cached inventory and only trigger a refresh by calling `CapabilitySessionsClient.refreshInventory` when the user explicitly taps “Refresh”.

3. Check/cleanup:
   - Убедись, что больше никто кроме сессии не вызывает runListModels.
   - Clean up tests to assert that inventory hydration comes from `SessionState`, not ad-hoc `setupSessions.run*` calls, and add coverage for the manual refresh path.

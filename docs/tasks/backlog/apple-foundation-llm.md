# Apple Foundation LLM

## Контекст
- Сейчас LLM провайдеры: Ollama (локальный HTTP) и server-backed (realtime).
- Нужен on-device LLM через Apple Foundation Models (macOS 26 / iOS 26), чтобы запускать чат без сервера.
- После реализации Apple Foundation LLM станет дефолтным LLM провайдером.
- В проекте уже есть `ProviderKind.apple` (TTS), поэтому для LLM важно переиспользовать этот kind и не плодить новые сущности.

## Задачи
- [ ] Добавить LLM capability для Apple Foundation моделей (например, `AppleFoundationLlmCapability`), используя `PromptOrchestrator` и `LlmSession` event stream; поддержать отмену и ошибки через существующие типы (`ProviderError`, `LlmResponseResult`).
- [ ] Подключить новую capability в `LlmCapabilityFactory` и `CapabilitySessionRegistry` для `.llm`, оставив `ProviderKind.apple`, `ConnectionType.onDevice`, `StorageKind.system` без новых provider-kind.
- [ ] Реализовать инвентарь моделей: получить список Foundation моделей (или единый default), маппить в `CapabilityInventoryItem.llmModel` и отдавать через `CapabilitySessionsClient.refreshInventory`.
- [ ] Обновить setup/selection UX: LLM выбор должен показывать Apple provider и список моделей, без контекстного слайдера; корректно обрабатывать отсутствие моделей и ошибки сессии.
- [ ] Обновить bootstrap/selection по умолчанию: выбирать Apple Foundation LLM и модель по умолчанию, с fallback на текущий провайдер если Apple недоступен.
- [ ] Тесты: покрыть selection-поток (смена провайдера, выбор модели), успех/ошибка LLM-сессии, и базовый inference happy-path для Apple LLM.

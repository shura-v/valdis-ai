# Apple Foundation LLM

## Контекст
- Сейчас LLM провайдеры: Ollama (локальный HTTP) и server-backed (realtime).
- Нужен on-device LLM через Apple Foundation Models (macOS 26 / iOS 26), чтобы запускать чат без сервера.
- После реализации Apple Foundation LLM становится дефолтным на macOS, а на iOS по умолчанию используется server-backed (независимо от Apple Intelligence).
- В проекте уже есть `ProviderKind.apple` (TTS), поэтому для LLM важно переиспользовать этот kind и не плодить новые сущности.

## Референсы
### Официальная документация
- https://developer.apple.com/documentation/FoundationModels
- https://developer.apple.com/documentation/FoundationModels/generating-content-and-performing-tasks-with-foundation-models
- https://developer.apple.com/documentation/foundationmodels/tool
- https://developer.apple.com/documentation/foundationmodels/expanding-generation-with-tool-calling

### Примеры и внешние разборы
- https://github.com/rudrankriyam/Foundation-Models-Framework-Example
- https://www.createwithswift.com/exploring-the-foundation-models-framework/
- https://www.crossroad-tech.com/entry/AppleFoundationModelsFramework_SimpleExample

## Задачи
- [x] Добавить LLM capability для Apple Foundation моделей (например, `AppleFoundationLlmCapability`), используя `PromptOrchestrator` и `LlmSession` event stream; поддержать отмену и ошибки через существующие типы (`ProviderError`, `LlmResponseResult`).
- [x] Подключить новую capability в `LlmCapabilityFactory` и `CapabilitySessionRegistry` для `.llm`, оставив `ProviderKind.apple`, `ConnectionType.onDevice`, `StorageKind.system` без новых provider-kind.
- [x] Реализовать инвентарь моделей: получить список Foundation моделей (или единый default), маппить в `CapabilityInventoryItem.llmModel` и отдавать через `CapabilitySessionsClient.refreshInventory`.
- [x] Обновить setup/selection UX: LLM выбор должен показывать Apple provider и список моделей, без контекстного слайдера; корректно обрабатывать отсутствие моделей и ошибки сессии.
- [x] Обновить bootstrap/selection по умолчанию: на macOS выбирать Apple Foundation LLM и модель по умолчанию, на iOS — server-backed (независимо от Apple Intelligence).
- [x] Тесты: покрыть selection-поток (смена провайдера, выбор модели), успех/ошибка LLM-сессии, и базовый inference happy-path для Apple LLM.
- [x] Тесты: базовые unit-тесты AppleFoundationLlmCapability (listModels, empty prompt, pre-start cancel).

## Следующий шаг
- См. `docs/tasks/llm-glue-orchestration.md` (только glue-рефакторинг, без LangGraph).

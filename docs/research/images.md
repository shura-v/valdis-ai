# Поддержка входных изображений в `chat/completions`

Дата: 15 февраля 2026

Область:
- Поддержка на уровне API у провайдеров (официальная документация).
- Текущий статус интеграции в Valdis.

## Сводная таблица

| Провайдер | Текущий API в Valdis | Поддерживаются ли картинки? |
|---|---|---|
| OpenAI | OpenAI-compatible `chat/completions` | Да (API провайдера поддерживает входные изображения в chat completions; зависит от модели) |
| OpenRouter | OpenAI-compatible `chat/completions` | Да (API провайдера поддерживает входные изображения в chat completions; зависит от модели) |
| xAI (Grok) | OpenAI-compatible `chat/completions` | Да (API провайдера поддерживает входные изображения в chat completions; зависит от модели) |
| LM Studio | OpenAI-compatible `chat/completions` | Да (сервер поддерживает text+image chat completions; зависит от модели) |
| DeepSeek | OpenAI-compatible `chat/completions` | Явно не задокументировано (пока считаем неподтвержденным) |
| Ollama | Нативный Ollama `/api/chat` | Да (зависит от vision-модели; в нашем runtime не через OpenAI-путь) |
| Anthropic (Claude) | Нативный Anthropic `/v1/messages` | Да (API провайдера поддерживает изображения в Messages API; зависит от модели) |
| Apple Foundation Models | Нативный API фреймворка `FoundationModels` | В текущем публичном prompt API нет прямого image input |

Примечание по Apple (чтобы не потерялось):
- Потенциальный обходной путь: интеграция через tooling (например, vision/OCR/classification на стороне приложения, затем передача извлеченного текста/структуры в FoundationModels).
- Текущий статус: неясно и в нашем production-стеке пока не определено; считаем исследовательским направлением.

## Не-OpenAI-compatible пути в Valdis

- Путь Ollama в Valdis нативный: `/api/chat` (в runtime это не OpenAI `chat/completions`).
- Путь Anthropic в Valdis нативный: `/v1/messages` через `SwiftAnthropic` (в runtime это не OpenAI-compatible endpoint).
- Путь Apple Foundation Models нативный framework API (без OpenAI HTTP endpoint).

## Текущий статус реализации в Valdis

- OpenAI-compatible builder payload сейчас формирует только текстовые части контента.
  - `Valdis/Core/v2/Capabilities/OpenAICompatibleLlmCapability.swift`
  - `Valdis/Core/v2/Capabilities/OpenAICompatibleLlmCapability+OpenAI.swift`
- Ollama runtime path использует нативный `/api/chat` со своим request body.
  - `Valdis/Core/v2/Capabilities/OllamaLlmCapability.swift`
- Anthropic runtime path использует нативный `createMessage(...)`.
  - `Valdis/Core/v2/Capabilities/AnthropicLlmCapability.swift`

## Источники

- OpenAI Chat Completions:
  - https://platform.openai.com/docs/api-reference/chat/
- OpenRouter image inputs:
  - https://openrouter.ai/docs/features/multimodal/images
- xAI chat completions (legacy) + image understanding:
  - https://docs.x.ai/developers/model-capabilities/legacy/chat-completions
- LM Studio OpenAI-compatible endpoints:
  - https://lmstudio.ai/docs/developer/openai-compat
- DeepSeek model/features:
  - https://api-docs.deepseek.com/quick_start/pricing

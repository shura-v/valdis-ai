# Снимок статуса Responses API

Дата: 15 февраля 2026

- Ollama: `Responses` есть (`/v1/responses`), но сейчас stateless (без полноценного server-side состояния треда).
- DeepSeek: публичная документация в основном про `POST /chat/completions`; есть toggle `thinking`, но публичный эквивалент `/v1/responses` явно не задокументирован.
- Claude (Anthropic): нативный API — `POST /v1/messages`; OpenAI-style `Responses` API нет. OpenAI-compatible слой для chat completions существует.
- Grok (xAI): `Responses` есть и позиционируется как предпочтительный путь; `chat/completions` считается legacy.
- OpenRouter: `Responses API` есть, сейчас в статусе Beta и stateless.
- Apple Foundation Models: нативный Apple framework, не OpenAI HTTP API; концепта endpoint `/v1/responses` нет.

## Что использует Valdis сейчас

- OpenAI-compatible стек (OpenAI/OpenRouter/DeepSeek/Grok/LM Studio): chat completions через `client.chats(query:)`.
  - `Valdis/Core/v2/Capabilities/OpenAICompatibleLlmCapability.swift:235`
- Anthropic: messages через `service.createMessage(...)`.
  - `Valdis/Core/v2/Capabilities/AnthropicLlmCapability.swift:257`
- Ollama: нативный `/api/chat` (с `think: false`) и `/api/generate` для unload.
  - `Valdis/Core/v2/Capabilities/OllamaLlmCapability.swift:364`
  - `Valdis/Core/v2/Capabilities/OllamaLlmCapability.swift:345`
- Apple Foundation Models: нативный streaming через `session.streamResponse(...)`.
  - `Valdis/Core/v2/Capabilities/AppleFoundationLlmCapability/AppleFoundationLlmCapability.swift:111`

## Блокеры миграции "все сразу" (только OpenAI-compatible)

- DeepSeek: основной публичный контракт всё ещё вокруг `POST /chat/completions` (+ `thinking`); явно задокументированного эквивалента `responses` в публичной документации нет.
- OpenRouter: `Responses` есть, но отмечен как Beta, поэтому выше риск изменений совместимости.
- LM Studio (частично): `POST /v1/responses` есть, но поведение/поддержка зависят от установленной у пользователя версии LM Studio, поэтому fallback всё ещё нужен.

Не являются блокерами для этой миграции:

- OpenAI и xAI: `Responses` поддерживается и позиционируется как preferred/modern путь.
- Anthropic и Apple Foundation Models: отдельные capabilities со своими нативными API; это не поверхность OpenAI-compatible миграции.

## Источники

- https://platform.openai.com/docs/guides/migrate-to-responses
- https://docs.ollama.com/openai
- https://api-docs.deepseek.com/
- https://api-docs.deepseek.com/api/create-chat-completion
- https://platform.claude.com/docs/en/api/overview
- https://docs.claude.com/claude/reference/messages_post
- https://docs.x.ai/docs/guides/responses-api
- https://docs.x.ai/developers/rest-api-reference/inference/chat
- https://openrouter.ai/docs/api-reference/responses-api/overview
- https://developer.apple.com/apple-intelligence/whats-new/
- https://developer.apple.com/videos/play/wwdc2025/286/

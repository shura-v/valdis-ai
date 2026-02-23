# Multimodal inference notes (Valdis)

Дата: 18 февраля 2026

Цель:
- Коротко зафиксировать, как устроен мультимодальный инференс по API.
- Показать, как это встраивается в текущие capability-реализации Valdis.
- Отдельно: Ollama (`/api/chat`), OpenAI-compatible (`OpenAI` SDK), Claude (`SwiftAnthropic`).

## 1) Ollama (`/api/chat`)

### Что важно по API

- Endpoint: `POST /api/chat`.
- Сообщения передаются массивом `messages`.
- Для vision-моделей пользовательское сообщение может содержать `images` (обычно base64-строки).

### Как сейчас в Valdis

- Capability: `Valdis/Core/v2/Capabilities/OllamaLlmCapability.swift`.
- Payload собирается в `ChatRequest`:
  - `model`
  - `messages`
  - `stream`
  - `options`
  - `think`
- Сейчас `messages` формируются из `OllamaPromptBuilder.Message`, где есть только:
  - `role`
  - `content`
  (см. `Valdis/Core/v2/Capabilities/OllamaPromptBuilder.swift`)

Итог: текущая реализация Ollama в Valdis текстовая; мультимодальность потребует расширения типа message (добавить `images`) и маппинга attachments -> base64.

### Пример payload (text-only, текущий)

```json
{
  "model": "qwen2.5:14b",
  "messages": [
    { "role": "system", "content": "You are a helpful assistant." },
    { "role": "user", "content": "Summarize this" }
  ],
  "stream": false,
  "options": { "num_keep": 512, "num_predict": 1024 },
  "think": false
}
```

### Пример payload (multimodal, целевой для vision-модели)

```json
{
  "model": "llama3.2-vision",
  "messages": [
    { "role": "system", "content": "You are a helpful assistant." },
    {
      "role": "user",
      "content": "What is on this image?",
      "images": ["<base64-image-1>"]
    }
  ],
  "stream": false
}
```

### Что будет, если отправить картинки в non-vision модель Ollama

- Типичный сценарий: Ollama вернёт non-2xx (часто `400`) с текстом ошибки в body (например, про неподдерживаемый image input для выбранной модели).
- На уровне capability это ловится как ошибка:
  - `OllamaLlmCapability` проверяет HTTP статус;
  - для non-2xx берёт body как message (или `HTTP <code>`);
  - бросает `ProviderError.operationFailed(message)`.
- То есть на уровне `Capability` ошибка не теряется: она формируется и поднимается вверх как failure.

Нюанс:
- Если конкретный runtime/model вдруг начнёт молча игнорировать `images` и вернёт `200`, тогда capability воспримет ответ как успешный (это уже поведение самого провайдера/модели, а не клиента).

## 2) OpenAI-compatible через `OpenAI` SDK (наша реализация)

### Как сейчас в Valdis

- Capability: `Valdis/Core/v2/Capabilities/OpenAICompatibleLlmCapability.swift`.
- SDK: `import OpenAI`.
- Формирование сообщений: `OpenAIPromptBuilder.makeMessages(...)`.
  - `system`/`assistant`: `.textContent(...)`
  - `user`: `.contentParts([ .text(...) ])`
- Отправка: `client.chats(query: query)` с `ChatQuery`.
- Конфиг клиента (`host/scheme/basePath/headers`) собирается в `makeClient()`.

Практически это означает: для user-сообщения уже используется массив `content parts`, но пока там только text-part.

### Пример фактического JSON-формата (эквивалент SDK-конструкции сейчас)

```json
{
  "model": "gpt-4.1",
  "messages": [
    { "role": "system", "content": "You are a helpful assistant." },
    {
      "role": "user",
      "content": [
        { "type": "text", "text": "Describe this image" }
      ]
    }
  ],
  "max_completion_tokens": 1024
}
```

### Пример целевого multimodal формата (для OpenAI-compatible провайдеров)

```json
{
  "model": "gpt-4.1",
  "messages": [
    {
      "role": "user",
      "content": [
        { "type": "text", "text": "What do you see?" },
        {
          "type": "image_url",
          "image_url": { "url": "data:image/jpeg;base64,<...>" }
        }
      ]
    }
  ]
}
```

Примечание: точный набор полей может отличаться у разных OpenAI-compatible хостов, но структура `content parts` с `text` + `image_url` — базовый вектор для интеграции.

## 3) Claude через `SwiftAnthropic` (наша реализация)

### Как сейчас в Valdis

- Capability: `Valdis/Core/v2/Capabilities/AnthropicLlmCapability.swift`.
- SDK: `@preconcurrency import SwiftAnthropic`.
- Формирование запроса:
  - `AnthropicPromptBuilder.makeParameter(...) -> MessageParameter`
  - `messages` создаются как `MessageParameter.Message(..., content: .text(...))`
  - `system` объединяется отдельно в `MessageParameter.System.text(...)`
- Отправка: `service.createMessage(parameter)`.

Итог: текущая Claude-интеграция в Valdis тоже текстовая; для multimodal нужно перейти на content blocks с image source.

### Пример фактического JSON-формата (эквивалент текущей SDK-конструкции)

```json
{
  "model": "claude-3-5-sonnet-latest",
  "max_tokens": 1024,
  "system": "You are a helpful assistant.",
  "messages": [
    { "role": "user", "content": "Describe this image" }
  ]
}
```

### Пример целевого multimodal формата (Claude Messages API)

```json
{
  "model": "claude-3-5-sonnet-latest",
  "max_tokens": 1024,
  "messages": [
    {
      "role": "user",
      "content": [
        { "type": "text", "text": "What is in this image?" },
        {
          "type": "image",
          "source": {
            "type": "base64",
            "media_type": "image/jpeg",
            "data": "<base64>"
          }
        }
      ]
    }
  ]
}
```

## 4) Ключевой вывод для текущего кода

- Во всех трёх capability-путях в Valdis сейчас текстовый prompt-пайплайн.
- На уровне `PromptChunk` (`content: String`) и `PromptOrchestrator` history сейчас нет image-part представления.
- Для полноценной мультимодальности нужно добавить внутреннюю модель content-parts и отдельный mapping:
  - Ollama: `images` в `/api/chat`.
  - OpenAI-compatible: `content[]` с `image_url`.
  - Claude: `content[]` с `image` block.

---

## Update: 23 февраля 2026 — image output в текущих chat/messages ручках

Скоуп этого апдейта:
- Только **текущие** ручки чата/сообщений.
- Без новых/отдельных image endpoints (`/images/generations` и аналоги).

Статусы:
- `Гарантировано` — ручка явно документирует image output type/поле в ответе.
- `Возможно` — ручка совместимая/проксирующая, но image output зависит от backend/model и не гарантируется контрактом самой ручки.
- `Нет` — в контракте текущей ручки image output type не заявлен.

| Провайдер | Текущая ручка | Статус image output | Что реально возвращает по контракту |
|---|---|---|---|
| Ollama | `POST /api/chat` | **Гарантировано** | `message.content` (text), `message.images` (array), `thinking`, `tool_calls` |
| OpenAI-compatible (OpenAI/OpenRouter/DeepSeek/Grok через `/v1/chat/completions`) | `POST /v1/chat/completions` | **Нет** | `choices[].message` с текстом/tool-calls (модель chat/completions не описывает image output type) |
| LM Studio (OpenAI-compatible) | `POST /v1/chat/completions` | **Возможно** | OpenAI-like `choices[].message`; сама ручка не обещает image output type, но backend может вернуть дополнительные поля |
| Anthropic | `POST /v1/messages` | **Нет** | `content[]` с text/tool/thinking блоками; image как стандартный assistant output block не заявлен |

Примечания по OpenAI-compatible внутри этого файла:
- Для `openai/openrouter/deepseek/grok` в рамках текущей ручки `chat/completions` считаем статус `Нет`.
- Если у конкретного провайдера есть отдельная image-ручка, это вне данного скоупа.

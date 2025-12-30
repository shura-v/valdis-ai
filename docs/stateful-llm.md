# Stateful LLM flow (Apple)

## Init / summary0
- Берём историю разговора из БД **без нового user**.
- Строим envelope через `PromptOrchestrator`: system prompts + history + summarizer prompt (`"summarize this conversation"`), оркестратор сам триммит под лимит.
- Собираем `Transcript` для summarizer session: instructions = system prompts, history = envelope.history без summarizer prompt.
- Создаём summarizer `LanguageModelSession(model: transcript:)`, отправляем summarizer prompt через `streamResponse`, получаем `summary0`.
- Создаём conversation session `LanguageModelSession(model: transcript:)` с instructions = system + summary0, entries пустые. Отправляем новый user text в session.

## Обычный turn (stateful)
- Берём существующую session из runtimeStore.
- Отправляем **только текущий user text** (`streamResponse(to:)`), оркестратор/история не участвуют.

## Overflow / retry
- Берём живой transcript из session (`statefulContext(dropLastUser: true)`): instructions + history.
- Через `PromptOrchestrator` триммим (system prompts из resolver, fallback — base config), history + summarizer prompt; summarizer prompt в transcript не кладём.
- Summarizer session → новый summary1.
- `clearRuntime` → новая conversation session с base system prompts + summary1, entries пустые.
- Один retry того же user text. Если конфиг отсутствует — fail-fast (не создаём сессию без system prompts).

## Инварианты
- 1 conversation session на `conversationId`.
- Summarizer session не кешируем.
- Обычные ходы без оркестратора/истории.
- Источник transcript/instructions для overflow — живая Apple session; БД не используем.
- Summarizer prompt участвует в trimming, но не попадает в transcript.

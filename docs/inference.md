# Inference flow (v2)

## Общий HTTP-путь: проверен на fixtures, ещё не включён в рабочую фабрику

Для нового `ProviderKind.http` локальный чат и WebSocket-вход сходятся в `LocalMessageFacet`. `LlmSession` владеет задачей хода, начиная с подготовки контекста; генерацию и раунды инструментов ведёт SDK. При смене провайдера `teardown()` отменяет незавершённые ходы и дожидается их выхода. Финал публикует слой разговора: если публикация уже началась, следующий ход того же разговора переходит в `streaming` только после неё. Вытесненный до публикации ход не меняет состояние нового ответа. Отдельно остаётся [приёмка системной роли Anthropic](tasks/any-language-model-http-turn.md).

`HttpLlmCapability.listModels` использует тот же авторизованный HTTP-транспорт, что и генерация. Пути считаются относительно заданного Base URL, включая его префикс:

| API | Запрос списка | Страницы |
|---|---|---|
| `completions`, `responses` | `GET models` | Один ответ `data` |
| `anthropic` | `GET v1/models` | Пока `has_more`, следующий запрос передаёт `last_id` как `after_id` |

Список сохраняет ID и порядок сервера. При отсутствии метаданных поддержка изображений и инструментов остаётся `.unknown`; для Anthropic явный `capabilities.image_input.supported` задаёт только поддержку изображений. Ошибка HTTP, битый список или некорректный курсор дают `AppError`: приложение не выбирает другую модель и не пробует нативный endpoint. Проверено на тестовом транспорте и in-memory хранилище.

## Действующий путь рабочей фабрики

`LlmCapabilityFactory` по-прежнему создаёт отдельные адаптеры Ollama, OpenAI-compatible и Anthropic; описанный выше общий путь не заменил их в пользовательских подключениях. Apple остаётся на `InferenceRunner`.

- **Entry points**: Server-backed providers never hit `InferenceRunner`. They run remotely and are driven by the server's `LocalMessageFacet`; the client only proxies, while the server owns summarization and emits checkpoints. The client never builds/applies summary locally for server-backed requests.
- **Runner modes**: `InferenceRunner` decides stateful vs stateless by provider kind (`apple` → stateful, `ollama` → stateless; whisper out of scope).
- **Runtime store**: `ConversationRuntimeStore` tracks the active inference task per conversation and, for Apple, holds a single live `LanguageModelSession` per conversation (reused until reset/overflow). Summarizer sessions are ephemeral.
- **Prompt assembly**:
  - Stateful (Apple): при создании новой сессии инструкции = `system + safety + summaryCheckpoint`, а transcript дополняется хвостом последних 100 chat-сообщений (без зависимости от позиции summary). Хвост режется оркестратором под ~25% окна с текущим user как trailing якорем; перед созданием сессии trailing user выбрасываем, чтобы не задвоить его в первом turn. Если сессия уже есть, реюзим её и отправляем только новый user-текст.
  - Stateless (Ollama): каждый turn собирает промпт как `summaryCheckpoint + trimmed chat tail + trailing user`. Summary всегда включается как system-инструкция (даже если чекпоинт старше хвоста) и не триммится; хвост истории (chat-kind) берём как последние 100 сообщений, режем оркестратором под ~25% окна с текущим user как trailing якорем (user остаётся только в конце и не дублируется в хвосте). Итоговый `PromptEnvelope` содержит system (с summary) + trimmed tail + текущий user.
- **Summary engine selection**: Controlled by a local flag; по умолчанию считаем summary текущим провайдером. Если явно включили Apple и `SystemLanguageModel.default` доступен — можно считать через Apple; иначе используем активный провайдер. Summaries хранятся как `summaryCheckpoint` сообщения и уходят по WS; runtime store не кеширует summary и не держит summarizer sessions.
- **History sources**: Apple paths use the live transcript from the active `LanguageModelSession`; stateless uses DB snapshots. No cross-fallback between transcript and snapshots. Server-backed uses server-side context only.
- **Instructions guardrail**: When a summary is present, instructions append a warning to trust transcript over summary if they disagree.
- **Proactive overflow prevention**:
  - Apple (stateful): count tokens for the live transcript + instructions + trailing user against `ProviderDefaults.LLM.Apple.maxPromptTokens`. If over: summarize the live transcript, store checkpoint, clear runtime, recreate session with new instructions, resend the last user turn.
  - Ollama (stateless): build the would-be prompt envelope from DB snapshots (system + safety + summaryCheckpoint + tail after checkpoint + trailing user), count tokens with provider tokenizer against the Apple window. If summary уже помещается после тримминга (post-summary хвост не откусился) — новую summary не считаем. Если всё ещё over: summarize snapshots (`summarizeSnapshotsWithProviderChoice`), store checkpoint, rebuild instructions with summary, reset runtime, resend the last user turn as a stateless request.
- **Overflow handling**: Apple retries with live transcript summary+reset (skips retry if live context or latest user is unavailable); other providers surface an error unless proactive summary already handled it.

## Редактирование сообщений

- Находим последний `summaryCheckpoint` до редактируемого сообщения и берём историю `kind == .chat` между чекпоинтом и редактируемым сообщением.
- Поднимаем stateful session с инструкциями (`system + summaryCheckpoint + safety`) и отправляем отредактированный текст как user turn (без пересчёта старых summary).
- Источник истории: для Apple — live transcript; для stateless (Ollama) — снапшоты из БД. Нет фолбэков между источниками.

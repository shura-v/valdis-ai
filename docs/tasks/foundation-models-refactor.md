# План рефакторинга: Apple stateful session + summary0 через Transcript

## Термины

* **DB history** — история сообщений разговора из БД (user/assistant), **без нового user**, который только что добавили.
* **Summarizer prompt** — фиксированное user-сообщение: `"summarize this conversation"`.
* **PromptOrchestrator** — единственная штука, которая делает trimming под лимит Apple (с учётом system + summarize prompt).
* **Transcript** — вход для `LanguageModelSession(model:transcript:)`, содержит:

  * `instructions` entries (их может быть несколько: system, summary и т.п.)
  * `entries` (user/assistant диалог)

---

## A) Первый запуск conversation session (init с summary0)

### A1) Подготовить summary0 (summarizer session)

1. **Берём из БД** всю историю по `conversationId`, **без нового user message** (который только что добавили).

2. **Строим вход для trimming через PromptOrchestrator**:

   * system prompt (как обычно)
   * вся DB history (user/assistant)
   * **последним сообщением добавляем** `Summarizer prompt` (`"summarize this conversation"` как user)
     → вызываем `PromptOrchestrator` и получаем `promptEnvelope` (уже обрезанный и гарантированно влезаюший).

3. **Собираем `Transcript` для summarizer session из `promptEnvelope`**:

   * Берём `promptEnvelope.history` (или эквивалент, который содержит user/assistant messages)
   * **выкидываем последний message** (это `Summarizer prompt`)
   * `Transcript.instructions`:

     * entry: system prompt (как instructions)
     * (если у вас orchestrator возвращает ещё какие-то system pieces — складываем их сюда же)
   * `Transcript.entries`:

     * все оставшиеся user/assistant сообщения после trimming (в том же порядке)

4. **Создаём summarizer `LanguageModelSession(model:transcript:)`** на этом transcript.

5. **Вызываем** `respondTo(Summarizer prompt)` в summarizer session → получаем `summary0`.

> Важно: `Summarizer prompt` участвовал в trimming, но **не лежит** в transcript — он идёт отдельным `respondTo`.

---

### A2) Создать conversation session с system + summary0

6. **Создаём transcript для conversation session**:

   * `Transcript.instructions` entries:

     1. system prompt
     2. `summary0`
   * `Transcript.entries` = пусто (на MVP)

7. **Создаём conversation `LanguageModelSession(model:transcript:)`** и кладём её в `runtimeStore` (инвариант 1 session на conversationId).

8. **Отправляем новый user message** (тот, который был добавлен “сейчас”) через `respondTo(userText)` в conversation session.

---

## B) Обычный turn (session уже есть)

1. Берём existing conversation session из store.
2. **Никакого orchestrator, никакой history**.
3. `respondTo(currentUserText)`.

---

## C) Overflow / exceededContextWindowSize (не первый turn)

Когда `respondTo(userText)` упал с overflow:

1. Берём из **живой conversation session**:

   * текущие `instructions` entries
   * `transcript.entries`
   * **выкидываем последний user entry**, на котором упали

2. **Через PromptOrchestrator делаем trimming для summary1**, но уже для входа summarizer’а:

   * в orchestrator отдаём: `instructions (как system)` + trimmed transcript entries + `Summarizer prompt` последним
   * получаем `promptEnvelope` (влезает)

3. Собираем **Transcript для summarizer** из envelope:

   * instructions entries = текущие instructions
   * entries = envelope history без последнего summarize prompt

4. Создаём summarizer session `LanguageModelSession(model:transcript:)`.

5. `respondTo(Summarizer prompt)` → получаем `summary1`.

6. `clearRuntime(conversationId)` (снести conversation session).

7. Создаём **новую conversation session**:

   * transcript.instructions: system prompt + summary1
   * transcript.entries: пусто
   * кладём в store

8. **Один retry**: повторяем `respondTo(тот же userText)`.

9. Если overflow случился на **первом user message** (нет предыдущего контекста) → ошибка без retry.

---

## Инварианты, которые сохраняются

* 1 conversation session на `conversationId` в момент времени
* summarizer session не кешируется
* обычные ходы не используют orchestrator и не тащат историю
* источник транскрипта/instructions для overflow — **живая Apple session**, не БД
* “summarize this conversation” участвует в trimming, но не попадает в transcript

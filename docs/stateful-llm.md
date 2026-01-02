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

> Если `DB history` пустая (нет ни одного предыдущего сообщения), пропускаем summarizer: `summary0 = ""`, сразу создаём conversation session (см. A2) и шлём текущий user в неё.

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

5. **Вызываем** потоковую генерацию `streamResponse(to: Summarizer prompt)` (или эквивалент) в summarizer session → аккумулируем дельты и получаем `summary0`.

> Важно: `Summarizer prompt` участвовал в trimming, но **не лежит** в transcript — он идёт отдельным `respondTo`.

---

### A2) Создать conversation session с system + summary0

6. **Создаём transcript для conversation session**:

   * `Transcript.instructions` entries:

     1. system prompt
     2. `summary0`
     3. safety: `If the conversation transcript contradicts the summary, trust the transcript; the summary may be incomplete.`
   * `Transcript.entries` = пусто (на MVP)

7. **Создаём conversation `LanguageModelSession(model:transcript:)`** и кладём её в `runtimeStore` (инвариант 1 session на conversationId).

8. **Отправляем новый user message** (тот, который был добавлен “сейчас”) через `respondTo(userText)` в conversation session.

---

## B) Обычный turn (session уже есть)

1. Берём existing conversation session из store.
2. **Никакого orchestrator, никакой history**.
3. `streamResponse(to: currentUserText)`; оркестратор не нужен.

---

## C) Overflow / exceededContextWindowSize (не первый turn)

Когда `respondTo(userText)` упал с overflow:

1. Берём из **живой conversation session**:

   * текущие `instructions` entries
   * `transcript.entries`
   * **выкидываем последний user entry**, на котором упали (если его нет в transcript — просто не удаляем ничего; overflow мог случиться до записи user)

2. **Через PromptOrchestrator делаем trimming для summary1**, но уже для входа summarizer’а:

   * в orchestrator отдаём: `instructions (как system)` + trimmed transcript entries + `Summarizer prompt` последним
   * получаем `promptEnvelope` (влезает)

3. Собираем **Transcript для summarizer** из envelope:

   * instructions entries = текущие instructions
   * entries = envelope history без последнего summarize prompt

4. Создаём summarizer session `LanguageModelSession(model:transcript:)`.

5. `streamResponse(to: Summarizer prompt)` → аккумулируем дельты, получаем `summary1`.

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

## Дополнения и уточнения
- Summarizer prompt хранится как одна константа (`"summarize this conversation"`), с явными role-префиксами в orchestrator (`User:`/`Assistant:`) на входе trimming.
- Допустимые роли в Transcript: `instructions` (system + summary), `user`, `response`. `LanguageModelSession(model: transcript:)` не принимает замыкание `instructions:` одновременно — инструкции задаём только через entries.
- В overflow-пути и init-пути используем один и тот же PromptOrchestrator для тримминга; роль Summarizer prompt — только вход в `streamResponse`, не часть Transcript.

## План реализации (чекбоксы)
- [x] Провайдерские конфиги: вынести константу Summarizer prompt, убедиться, что `promptConfigResolver` возвращает конфиг для Apple stateful; fail-fast, если нет конфига.
- [x] Хелпер Transcript из PromptEnvelope: сборка instructions (system + summary), user/assistant entries; флаг для выброса финального summarizer-чунка перед созданием summarizer transcript.
- [x] Init / summary0 — summarizer путь: если history пустая — пропустить summarizer; иначе orchestrator(system + history + summarizer prompt) → trimming → summarizer transcript → summarizer session → `streamResponse` для summary0.
- [x] Init / summary0 — conversation session: создать conversation session через `LanguageModelSession(model: transcript:)` с system + summary0 (без history), положить в store, отправить текущий user text.
- [x] Overflow (поведение из отдельной задачи): извлечь живой transcript, отрезать упавший user, тримминг через orchestrator с summarizer prompt (systemPrompts берем из текущих instructions, fallback — base config), новый summary, clearRuntime, новая session, один retry.
- [x] Тесты: пустая история скипает summarizer; init строит transcript без summarizer-чунка; trimming удерживает последний turn; overflow записывает summary и ретраит; fail-fast на отсутствии конфига.

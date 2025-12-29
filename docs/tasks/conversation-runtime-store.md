# Conversation runtime store

## Контекст
- Нужно свести управление локальными рантаймами (активный run, reuse сессий, memory checkpoints) в единый store и убрать дублирующие источники истины.
- Apple LanguageModelSession должен жить между запросами и храниться в общем runtime-ядре, без apple-специфики в сторе.
- Overflow контекста должен приводить к авто-summary и переинициализации сессии, пользователь видит ошибку только если первое сообщение слишком большое.

### Инварианты MVP (ничего лишнего)
- **Одна модель:** используем только `SystemLanguageModel.default` (Apple не даёт выбора моделей в этом MVP). Никаких Apple adapters.
- **Одна session на conversation:** на один `conversationId` в момент времени существует ровно одна `LanguageModelSession`.
- **Без "на всякий случай":** не добавлять `RuntimeKey`, `sessionConfigSnapshot/hash`, multi-session и лишние методы/ветки логики "на будущее".
- **Ollama/прочие runtime провайдеры вне скоупа:** эта задача не добавляет runtime для Ollama или другие модели.
- **Единственный источник транскрипта/инструкций:** берём их из актуальной Apple `LanguageModelSession` (conversation session) на момент пересчёта; не дублируем transcript/instructions в сторе/чекпоинтах “на всякий случай”.

## MVP флоу summary (без лишнего)

### Термины
- **conversation session** — основная `LanguageModelSession`, в которую мы отправляем сообщения пользователя и получаем ответы.
- **summarizer session** — отдельная `LanguageModelSession`, которая используется только для пересчёта summary.
- **summary** — компактная память, которая живёт в `instructions` conversation session (вместе с системным промптом).

### Инициализация conversation session (первое сообщение)
1) Если это первый turn в сессии:
   - берём хвост истории **без нового user message** (которое только что добавили в БД)
   - в **summarizer session** просим сделать `summary0`
2) Создаём **conversation session** с:
   - `instructions = SystemPrompt + summary0`
3) Отправляем новый `user message` в conversation session.

### Overflow / exceededContextWindowSize (не первый turn)
Когда отправка `user message` в conversation session упала с overflow:
1) В **summarizer session**:
   - берём **текущие instructions** (то есть `SystemPrompt + previousSummary`)
   - берём из transcript conversation session **все entries, кроме последнего user message**, на котором упали (транскрипт читаем из живой Apple session, не из копии в сторе)
   - просим сгенерировать **новый summary**, учитывая текущие instructions и переданную историю
2) Получаем `summary1` и сохраняем его (как новый checkpoint).
3) Создаём новую **conversation session** (или реинициализируем runtime) с:
   - `instructions = SystemPrompt + summary1`
4) Повторяем отправку того же `user message` уже в новую/сброшенную conversation session.

### Важные правила
- Упавшее `user message` **не включаем** в пересчёт summary.
- Исходные сообщения **всегда** храним как есть; summary — только memory для модели.
- Summary пересчитывается **только** в отдельной summarizer session.

## Acceptance criteria
- Инварианты MVP соблюдены: **default-only модель**, **1 session на conversationId**, никаких ключей/хэшей/мультисессий "на всякий случай".
- Apple `LanguageModelSession` живёт в store и переиспользуется между сообщениями.
- На overflow (не первый turn) происходит auto-summary + reset/recreate session + retry; ошибка видна только если overflow на первом user message.
- Нет второго источника истины для active inference.
- Сборка/тесты зелёные.

## Подзадачи
- [x] Расширить `ConversationRuntimeStore` под Apple Foundation: хранить per-conversation `LanguageModelSession` (conversation + summarizer) без лишних ключей/хэшей, с явными путями reuse/clear.
- [x] Встроить store в `AppleFoundationLlmCapability`/`InferenceRunner`: перестать создавать `LanguageModelSession` на каждый запрос, брать/сбрасывать сессии через store и очистки `LocalMessageFacet`/`RealtimeRoutes`.
- [x] Режимы в `InferenceRunner`: stateful vs stateless (capability не строит промпты).
  - Stateful (Apple `LanguageModelSession`): оркестратор нужен только для `instructions = system + summary` (тримминг внутри оркестратора). В `streamResponse(to:)` уходит **только текущий user text**, без ролей и без истории, как при новой, так и при реюзе сессии.
  - Stateless (Ollama): оркестратор строит полный `PromptEnvelope` с history/summary (тримминг), capability конвертирует его в массив сообщений и шлёт целиком.
- [x] Summary init (stateful): первый user turn → summary0 в summarizer session (PromptOrchestrator, role-префиксы, trimming), новая conversation session с `system + summary0`, шлём только новый user text. Источник history/instructions — живая Apple session; не держим отдельные копии.
- [ ] Initial session init via Transcript: собрать summary0 из `history.dropLast()` + системные промпты через оркестратор, применить тримминг по токенам; если история пустая — пропустить summarizer (summary0 = ""). Построить `Transcript` из обрезанного envelope (system → instructions, history → entries без финального summarizer чанка), инициализировать summarizer/conversation session через `LanguageModelSession(model:transcript:)`, финальный summarizer-чанк слать в `streamResponse(to:)`.
- [ ] Initial summarize prompt builder: финальный summarizer-чунк добавляется поверх истории перед триммингом; после тримминга он не входит в Transcript, а используется как prompt для summarizer session.
- [x] Overflow: детект и ветка в runner/capability (exceededContextWindowSize) без пересчёта.
- [ ] Overflow (вынести в отдельную задачу, часть 2): извлечь instructions + transcript (минус упавший user) из живой Apple session; summary1 через оркестратор (тримминг, role-префиксы), clearRuntime → новая session с `system+summary1` → один retry того же user; overflow на первом turn → ошибка. Включает тримминг transcript под Apple лимит.
- [x] Контракт stateful session (reuse): при reuse отправляем **только новый текст user** (без `User:`/`Assistant:` и без реплея history), инструкции задают контекст; reuse только при совпадении instructions, иначе новая session.
  - Reuse в store: одна session на conversationId; если меняем инструкции — явно делаем `clearRuntime` перед пересозданием. Summarizer session не кешируется, создаётся заново при каждом summary.
- [x] Summary checkpoint не храним: память/инструкции живут в Apple session; стор не дублирует summary.
- [ ] Тесты: покрыть stateful/stateless ветки, summary/overflow, reuse/clear.
  - `beginRun` отменяет предыдущий Task и не даёт late-finish стереть новый run.
  - `cancelInference` не трогает runtime/session; `clearRuntime` гасит и run, и sessions.
  - Overflow-путь: обрезка transcript, сохранение summary, reset/recreate, retry того же user message.
  - Reuse-путь: session переиспользуется между сообщениями (не создаётся новая на каждый запрос).
  - Summarizer trimming (PromptOrchestrator): при пересчёте summary, если `instructions + transcript` превышают лимит контекста, оркестратор обрезает старые entries, учитывая role-префиксы, оставляя минимум последний turn; запрос в summarizer session не падает с `exceededContextWindowSize`.
  - Summary retry after trimming: после overflow на user message и пересчёта summary с trimming, повторная отправка того же user message в новую conversation session проходит (без бесконечных ретраев).
- [ ] Обсудить с командой стратегию summary при редактировании сообщений.

# Conversation runtime store

## Контекст
- Нужно свести управление локальными рантаймами (активный run, reuse сессий, memory checkpoints) в единый store и убрать дублирующие источники истины.
- Apple LanguageModelSession должен жить между запросами и храниться в общем runtime-ядре, без apple-специфики в сторе.
- Overflow контекста должен приводить к авто-summary и переинициализации сессии, пользователь видит ошибку только если первое сообщение слишком большое.

### Инварианты MVP (ничего лишнего)
- **Одна модель:** используем только `SystemLanguageModel.default` (Apple не даёт выбора моделей в этом MVP). Никаких Apple adapters.
- **Одна session на conversation:** на один `conversationId` в момент времени существует ровно одна `LanguageModelSession`.
- **Без "на всякий случай":** не добавлять `RuntimeKey`, `sessionConfigSnapshot/hash`, multi-session и лишние методы/ветки логики "на будущее".
- **Оllama/прочие runtime провайдеры вне скоупа:** эта задача не добавляет runtime для Ollama или другие модели.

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
   - берём из transcript conversation session **все entries, кроме последнего user message**, на котором упали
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
- [ ] Встроить store в `AppleFoundationLlmCapability`/`InferenceRunner`: перестать создавать `LanguageModelSession` на каждый запрос, брать/сбрасывать сессии через store и очистки `LocalMessageFacet`/`RealtimeRoutes`.
- [ ] Реализовать overflow-поток: ловить `exceededContextWindowSize` (кроме первого user turn), строить summary в отдельной сессии по правилу задачи, пересоздавать conversation session с новым summary и ретраить тот же user message; на первом turn отдавать ошибку.
- [ ] Покрыть тестами reuse/clear/overflow: unit для стора, happy-path reuse, retry после summary, очистка при cancel/delete, инвариант «одна session на conversation».

## Риски
- Гонки между RealtimeRoutes и Facet при cancel/start — нужен единый супервизор (Facet).
- Type-erasure на `AnyObject` — касты держать строго внутри провайдера.
- Summary может галлюцинировать — исходные сообщения сохраняются всегда, summary только как memory.

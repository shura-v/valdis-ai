# Foundation Models follow-up

Задача: обсуждение и реализация последующих шагов по Apple stateful/summary.

Идеи для обсуждения:
- Что делать с summary при редактировании сообщений?
- Нужна ли стратегия “пересоздание сессии при смене инструкций” или оставляем только ручной reset?
- Как ограничивать history для summarizer под динамические лимиты?
- Нужно ли хранить/кодировать summary чекпоинты отдельно от session?

Добавляйте сюда пункты по мере появления. Пока только обсуждаем, не реализуем.

## Answers (current proposal)

Статусы: [x] готово/не требует реализации; [ ] требует реализации/решения.

- [x] Что делать с summary при редактировании сообщений?
  - Используем схему из `stateful-summary-replay.md`: находим последний `summaryCheckpoint` **до** редактируемого сообщения и собираем transcript из `kind == .chat` истории от этого чекпоинта до редактируемого сообщения. Запускаем stateful session с system + найденный summary + safety и кидаем отредактированный текст в `streamResponse`. Так получаем “правдивый” контекст без пересчёта старого summary.

- [x] Нужна ли стратегия “пересоздание сессии при смене инструкций”?
  - При стартe stateful-сессии инструкции всегда пересобираются из актуального checkpoint + safety + system. Пересоздание происходит при overflow (новый summary → новая session) и при явном старте новой session; отдельный механизм отслеживания изменений инструкций поверх этого не нужен в новом реплей-подходе.

- [x] Как ограничивать history для summarizer под динамические лимиты?
  - Держим текущий trimming через `PromptOrchestrator` (contextBudgetTokens из provider/params). История для transcript/summary фильтруется по `kind == .chat` и режется оркестратором; дополнительных ограничений не добавляем.

- [x] Нужно ли хранить/кодировать summary чекпоинты отдельно от session?
  - Нет: продолжаем хранить их как `Message` c `kind = summaryCheckpoint`, `role = assistant` в БД и слать через WS. Session собирает инструкции из последнего чекпоинта без отдельного хранилища.

- [x] Источник истории для overflow (Apple vs. унификация с Ollama):
  - Для Apple overflow используем только живой transcript stateful-сессии; если контекст недоступен — abort (без фолбэка).
  - Для других провайдеров вызываем явный метод `summarizeHistory(snapshots:)` с триммингом истории; никакого автоматического фолбэка между источниками.***

## Превентивный summary до overflow

- [x] Общий подсчёт: строим полный prompt envelope (system + summaryCheckpoint + safety + хвост истории после чекпоинта) и добавляем текущий user-текст только для оценки; считаем токены без trimming, лимит — Apple окно из ProviderDefaults.
- Stateful (Apple и др.):
  - [x] Используем live transcript stateful-сессии: собираем текущие instructions (system + summaryCheckpoint + safety), live history из сессии и текущий user как trailing, считаем токены без тримминга тем же токенайзером против `ProviderDefaults.LLM.Apple.defaultContextBudgetTokens`. Если сессия недоступна — оценку пропускаем. При превышении лимита запускаем `summarizeHistory(transcript:)` по live transcript, сохраняем summaryCheckpoint, очищаем runtime, пересоздаём stateful session с инструкциями (system + summary) и повторно отправляем последний user ход.
- Stateless (Ollama и др.):
  - [x] Для единственного stateless провайдера (Ollama) используем снапшоты из БД: собираем полный prompt envelope (system + safety + summaryCheckpoint + хвост истории после чекпоинта + текущий user как trailing) без тримминга, считаем токены провайдерским токенайзером против `ProviderDefaults.LLM.Apple.defaultContextBudgetTokens`. Если превышаем лимит — делаем summary по снапшотам через выбранный движок (`summarizeSnapshotsWithProviderChoice`), пишем summaryCheckpoint, пересобираем инструкции с summary, сбрасываем runtime и повторно отправляем последний user ход stateless-запросом.

- [x] Выбор движка для summary (простое правило):
  - Если у пользователя **включен Apple Intelligence** в настройках системы и `SystemLanguageModel.default` доступен — summary считаем **через Apple**.
  - Если Apple Intelligence выключен/недоступен — summary считаем **текущим активным LLM-провайдером** (той же сессией, которая обслуживает запрос).
  - Никаких скрытых фолбэков между источниками истории: для stateful берём live transcript; для stateless — снапшоты из БД.
  - Все summarize-методы capability создают summary как сообщение: пишем в БД и шлём WS event. Для server-backed: summary считает удалённый сервер и сам эмитит событие; клиентский runner локально summarize не вызывает.
  - План интеграции: обернуть существующий `AppleSummarizer` в метод `summarize` у Apple capability (`SummarizingLlmCapability`), и в раннере всегда вызывать `session.summarize` для выбранного двигателя (Apple при доступности, иначе активный провайдер) вместо прямого вызова `AppleSummarizer` в раннере.
  - Реализовано: Apple capability реализует `summarize` через `AppleSummarizer.streamTextResponse`, а раннер вызывает `session.summarize` и переключает движок между Apple/активным провайдером в зависимости от доступности.

# Stateful summary replay via persisted checkpoints

> Related follow-up: see `docs/tasks/foundation-models-followup.md` for overflow source (transcript-first + trimmed DB fallback), proactive summary under the minimal (Apple) context window, and cross-provider reuse of Apple checkpoints.

## Context
- Сейчас на старте stateful-сессии мы строим summary0 на лету и не реплеим историю в transcript (инструкции = system + summary + safety).
- Предлагаемая схема: опираться на уже сохранённые `summaryCheckpoint` (assistant, kind=`summaryCheckpoint`) и возвращать частичный replay чата после чекпоинта, чтобы улучшить качество ответов за счёт фактического контекста, а не только summary.
- Overflow-путь остаётся: пересчитываем свежий summary, сохраняем его как новый checkpoint, сбрасываем сессию и делаем один retry. Следующие старты используют этот последний checkpoint и реплеят только хвост после него (не полную историю).
- Если чекпоинта нет (новый диалог), стартуем с реплеем всей чат-истории; возможный overflow прикроется текущей retry-логикой и создаст первый checkpoint.

**Обобщённое правило реплея:** если есть checkpoint → реплеим только чат после него; если нет → реплеим всю чат-историю (с trimming). В обоих случаях summary/safety остаются только в instructions.

## Plan
- При создании stateful-сессии:
  - Находим последний `summaryCheckpoint` по `createdAt` (при равенстве — по `seq`/`id`), role=`assistant`.
  - Инструкции: system prompts + найденный summary + safety фраза `If the conversation transcript contradicts the summary, trust the transcript; the summary may be incomplete.`.
  - Transcript: только `kind == .chat` сообщения после этого чекпоинта; если чекпоинта нет — вся chat-история. Применяем текущий trimming (PromptOrchestrator) и не включаем summary/safety в transcript.
  - Отправляем текущий user текст в созданную session.
- При overflow:
  - Пересчитываем summary (как сейчас), сохраняем checkpoint в БД, сбрасываем session и ретраим. При следующем старте реплеим только чат после нового checkpoint.
- Везде фильтруем `kind == .chat` при сборке transcript; summary/safety остаются только в instructions.

## Checklist
- [ ] Добавить поиск последнего `summaryCheckpoint` при init stateful-сессии; настраивать instructions с system + summary + safety.
- [ ] Собирать transcript из chat-истории после чекпоинта (или всей истории, если чекпоинта нет) с существующим trimming.
- [ ] Сохранить текущую overflow-ветку: пересчёт summary, запись checkpoint, reset + retry.
- [ ] Гарантировать фильтрацию по `kind == .chat` при реплее, исключая summary/safety из transcript.
- [ ] Добавить покрытие: нет checkpoint → реплей всей истории; есть checkpoint → реплей хвоста; overflow → новый checkpoint → следующий старт без полного реплея.

## Acceptance
- Stateful-сессия стартует с инструкциями из последнего сохранённого summary и safety, а transcript содержит только чат после этого checkpoint (или всю чат-историю, если чекпоинта нет).
- Overflow генерирует новый checkpoint и уменьшает будущий реплей до хвоста после него.
- Prompt trimming/role-контракты сохраняются; summary/safety не попадают в transcript.

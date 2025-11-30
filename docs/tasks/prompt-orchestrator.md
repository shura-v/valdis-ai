% Prompt orchestrator

# Prompt orchestrator task

## Контекст
- `docs/tasks/prompts.md` описывает финальную схему системных сообщений: Global + (mode) + user custom инструкции.
- Сейчас `LocalMessageFacet`/`ServerBackedMessageFacet` пробрасывают в `InferenceRunner` только «prompt string» (последний user-месседж), а `OllamaPromptBuilder` (`Valdis/Core/v2/Capabilities/OllamaPromptBuilder.swift`) превращает историю в `{role, content}` без системных инструкций.
- Сервисы, завязанные на LLM (локальный inference, будущие серверные провайдеры), хотят получать одну и ту же структуру промпта, а адаптеры уже мапят её в свои HTTP/WebSocket форматы.

## Цели
1. Ввести единый `PromptOrchestrator`, который умеет:
   - брать историю (`[MessageSnapshot]`), глобальный промпт + модовый промпт из `docs/tasks/prompts.md` и необязательный `userCustomPrompt` (будет лежать в `LLMParams`).
   - возвращать структурированный `PromptEnvelope` (например, `systemPrompts: [PromptChunk]`, `history: [PromptChunk]`, `language: String`).
2. Научить `OllamaLlmCapability` и локальный inference вызывать orchestrator, а затем мапить `PromptEnvelope` на provider-specific формат (`/api/chat` messages, num_keep подсчёт и т.д.).
3. Подготовить API так, чтобы другие LLM провайдеры подключались без дублирования логики.

## План

### 1. Базовый контракт
- [x] Расширить `LLMParams` полем `userCustomPrompt: String?` (по умолчанию `nil`/`""`, совпадает с описанием в `docs/tasks/prompts.md`).
- [x] Завести перечисление режимов (`PromptMode.text/voice/title`) и перечисление языков/локалей (можно использовать уже выбранный язык приложения).
- [x] Определить `PromptChunk` (роль + текст) и `PromptEnvelope` (глобальные/system chunk’и + история + вычисленные параметры вроде `numKeepTokens`).
- [ ] Тексты глобальных/модовых промптов держим в отдельной документации (шаговая доступность, без дублирования в коде); оркестратор только подтягивает строки из неё или из общего ресурса.

### 2. PromptOrchestrator
- [ ] Новый тип (actor или struct с `Sendable`), принимающий `AppEnvironment`/`Language`, `PromptMode`, `LLMParams`, историю и helper для токенайзера (см. пример TikTokenSwift в `docs/tasks/prompts.md`).
- [ ] Методы:
  - [ ] `func makeEnvelope(mode: PromptMode, language: String, history: [MessageSnapshot], params: LLMParams?, transport: PromptTransport) -> PromptEnvelope`
  - [ ] внутри: добавляет `GLOBAL_PROMPT` → mode prompt (title/text/voice) → optional user prompt → history (user/assistant) с нужным лимитом.
- [ ] Счётчик токенов: вычисляет `num_keep` как описано в доке (количество токенов глобального/модового текста + запас + clamp к половине `num_ctx`). Orchestrator возвращает готовое значение, чтобы Ollama клиент просто подставлял его в `options`.

### 3. Provider-специфичный маппинг
- [ ] `OllamaPromptBuilder` переезжает на вход `PromptEnvelope` (использует `envelope.history` и `envelope.systemPrompts`).
- [ ] `OllamaLlmCapability` вызывает orchestrator → получает envelope → формирует `messages` (`system` chunk превращается в `{role: "system"}`) → `options.num_keep` берёт из envelope.
- [ ] Локальный inference (`LocalMessageFacet`/`InferenceRunner`) перед отправкой в capability также создаёт envelope, чтобы логи/diagnostics были консистентными.

### 4. Тесты
- [ ] Unit-тесты для orchestrator: проверяют комбинации Title/Text/Voice (набор системных сообщений соответствует `docs/tasks/prompts.md`), отбрасывание пустого `userCustomPrompt`, правильно считаемый `num_keep`. В тестах используем реальные строки глобального/модовых промптов, а не плейсхолдеры.
- [ ] Для `num_keep` тестируем обе ветки `min(count + запас, num_ctx / 2)` на разных `num_ctx`, чтобы гарантировать, что системные промпты никогда не ужимаются при стандартных 4k+ контекстах.
- [ ] Тесты для `OllamaPromptBuilderTests`: ожидать системный chunk + история, убедиться, что лимиты по `maxContextMessages` сохраняются.

### 5. Миграция/интеграция
- [ ] `LocalMessageFacet`/`ServerBackedMessageFacet` и `InferenceRunner` прокидывают `PromptMode` (например, текстовый чат по умолчанию `text`, аудио — `voice`, генератор тайтлов — `title`).
- [ ] Стоит задокументировать в README/архитектуре, что все capability клиенты получат уже собранный `PromptEnvelope` и не должны выдумывать глобальные промпты локально.

## Невходящие задачи
- Реализация пользовательских кастомных инструкций (UI/хранение) — только готовим поле.
- Поддержка других LLM провайдеров (рефактор затрагивает только текущие call-sites, но scaffolding должен позволять добавить новых позже).

## Acceptance
- Orchestrator покрыт тестами и выдаёт корректные комбинации сообщений (см. `docs/tasks/prompts.md`).
- Ollama и локальные пути используют orchestrator, а provider адаптеры ограничиваются простым маппингом.
- Документация обновлена (ссылка на orchestrator в `docs/tasks/prompts.md` или архитектурной заметке).

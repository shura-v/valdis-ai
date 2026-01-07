# OpenRouter provider (OpenAI-compatible chat)

Goal: добавить поддержку OpenRouter (и любых OpenAI-compatible) через новый `OpenAICompatibleLLMCapability` на MacPaw/OpenAI, с чат-движком messages[] → запрос → ответ → история.

## Scope
- Используем только Chat Completions (не Responses): ChatQuery(messages, model) → client.chats(query:).
- Новый `OpenAICompatibleLLMCapability` (рядом с существующим `OllamaLLMCapability`) на MacPaw/OpenAI: конфигурируем через host/basePath/custom headers; OpenAI по умолчанию, OpenRouter — baseURL `https://openrouter.ai/api/v1` + `Authorization: Bearer <key>`.
- Optional attribution для OpenRouter: `HTTP-Referer` (фиксированно valdis.app из `AppEnvironment.siteURL`) и `X-Title` (автоподстановка из `AppEnvironment.appName`, без UI-поля); для не-OpenAI провайдеров включать `Configuration.parsingOptions = .relaxed` из-за плавающего JSON.
- Стриминг: `chatsStream(query:)`, собираем delta.content текст по токенам, сразу проксируем в UI, по завершении дописываем полный assistant-ответ в историю.
- Модели: OpenAI — например, `gpt-4o-mini`; OpenRouter — строки вида `openai/gpt-4o-mini`, `anthropic/claude-...`.
- Провайдеры должны быть сбутстраплены в БД на старте и подхватывать настройки (api key, модель, base URL/атрибуция); для OpenAI-compatible используем `authKind = .bearer`.
- UI setup: отдельные формы для OpenAI-compatible провайдеров (только api key и модель, без редактируемых baseURL/basePath/Referer, атрибуция OpenRouter с фиксированным HTTP-Referer valdis.app и X-Title из `AppEnvironment.appName`), без инпута длины контекста; не храним API key в клиенте, если это не локальный прототип.

## Checklist
- [ ] Реализовать `OpenAICompatibleLLMCapability` на MacPaw/OpenAI с Chat Completions (`chats`/`chatsStream`, `.relaxed` для не-OpenAI).
- [ ] Добавить конфиги провайдеров: OpenAI (дефолт), OpenRouter (host/basePath + auth + optional атрибуция + `.relaxed`), с моделью как строкой.
- [ ] Bootstrap: на старте записывать OpenAI/OpenRouter провайдеры в БД с `authKind = .bearer`, чтобы их подхватывали настройки и capability-подбор.
- [ ] Настройки: сохранить/загружать api key (bearer), модель, host/basePath/атрибуцию (X-Title по умолчанию из `AppEnvironment.appName`) для OpenAI-compatible провайдеров и прокидывать в capability.
- [ ] UI setup: кастомизировать формы для OpenAI-compatible (ввод api key, модель, base URL, атрибуция OpenRouter без отдельного поля X-Title — берём из `AppEnvironment.appName`), без поля длины контекста, включить в выбор провайдера рядом с `OllamaLLMCapability`.
- [ ] Обновить/добавить тесты по `docs/tests.md`.

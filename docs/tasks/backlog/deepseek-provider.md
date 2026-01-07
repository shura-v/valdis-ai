# DeepSeek provider (OpenAI-compatible)

## Контекст
- Добавить провайдера DeepSeek как OpenAI-compatible по чеклисту `docs/new-openai-providers.md`.
- Базовый URL из их примера: `https://api.deepseek.com` (чат `POST /chat/completions`), авторизация Bearer через `DEEPSEEK_API_KEY`.

## Задачи
- [ ] Завести `openAICompatibleKind = "deepseek"` с записью в `ProviderDefaults.LLM.OpenAICompatible` (полный `baseURL` + параметры) и не ломать текущие дефолты OpenAI/OpenRouter.
- [ ] Бутстрап: `SelectionBootstrapper+OpenAICompatible` должен добавлять DeepSeek c `authKind = .bearer`, не меняя текущих дефолтных выборов.
- [ ] Setup UI: убедиться, что новый инстанс появляется в списке и форма OpenAI-compatible подставляет DeepSeek baseURL/плейсхолдеры; хранение ключа — как у остальных bearer.
- [ ] Capability: провалидировать, что `OpenAICompatibleLlmCapability` корректно собирает конфиг для DeepSeek (учитывая полный baseURL/path) и не требует отдельного path segment.
- [ ] Тесты: покрыть сиды/сохранение ключа/фабрику capability по `docs/tests.md`, добавить фикстуры с baseURL из примера.
- [ ] ParsingOptions: обобщить логику на все `openAICompatibleKind != "openai"` (не только openrouter) и ставить `Configuration.parsingOptions = .relaxed` для таких провайдеров.

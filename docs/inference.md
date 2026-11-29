# Инференс: промпт, история и HTTP

[Диаграмма локального и realtime-инференса (HTML)](architecture/inference-paths.html) · [Исходник (JSON)](architecture/inference-paths.json) · [Контракт клиента и сервера, восстановление связи](architecture/inference.md)

## Промпт и история в рабочей версии

`PromptOrchestrator` выбирает шаблоны по языку и режиму. В text и voice пользовательская системная инструкция дополняет глобальный и режимный промпты; в title запрос заголовка идёт последним сообщением пользователя, без пользовательской системной инструкции. Инструкции включённых инструментов добавляет приложение. Адаптер переводит готовый контекст в формат провайдера, не выбирая заново язык, режим или шаблоны.

При сборке контекста берутся последний `summaryCheckpoint` и до 100 последних сообщений `.chat`, независимо от позиции чекпоинта. Резюме входит в системные инструкции и не обрезается вместе с историей. При противоречии приоритет у исходного диалога. Для хвоста по умолчанию отводится четверть окна промпта; при обрезке учитываются системные инструкции и текущая реплика пользователя. Она передаётся один раз.

| | Apple (stateful) | `ProviderKind.http` (stateless) |
|---|---|---|
| Контекст хода | `ConversationRuntimeStore` хранит `LanguageModelSession` для беседы. Новая сессия получает инструкции и хвост без текущей реплики; при повторном использовании передаётся только новая реплика. | Внутри `LlmSession.runHttpTurn`, после завершения уже начатой публикации предыдущего ответа этой беседы, `prepareInferenceRequest` читает историю, а `StatelessPromptContext.prepare(request:session:)` собирает `PromptEnvelope` (инструкции, обрезанный хвост и текущая реплика) для `HttpLlmCapability`. Заголовки генерирует `ConversationTitleGenerator` через `InferenceSessionsClient.runInferenceEvents` → `LlmSession.createResponseEvents`. |
| Предупреждение переполнения | Оценка учитывает инструкции, живой transcript и новую реплику. При достижении `ProviderDefaults.LLM.safeMinimumPromptTokens` раннер пытается сохранить резюме, пересоздать сессию и повторить ход. | `StatelessPromptContext.prepare(request:session:)` оценивает снимки БД по тому же порогу. При наличии чекпоинта новое резюме нужно, только если обрезка теряет часть хвоста после него. После сохранения резюме текущая реплика отправляется с новыми инструкциями. |

При ошибке переполнения Apple повторяет ход, только если есть предыдущий контекст, последняя реплика пользователя и удалось подготовить резюме живого transcript. Снимки БД не подставляются вместо недоступного transcript. У stateless-адаптеров такого повтора нет. [Выбор модели для резюме](summary.md) отделён от сессии беседы: чекпоинт сохраняется сообщением, а не в кеше раннера.

**Редактирование.** Правка пользовательского сообщения отменяет активный ответ этой беседы и помечает более поздние сообщения удалёнными. Для нового хода доступны исправленный текст и предшествующий ему чекпоинт; прежний ответ не является частью сохранённого хвоста. История перечитывается перед запуском; ошибка чтения не заменяется пустым контекстом.

## Общий HTTP-провайдер (`ProviderKind.http`)

HTTP-подключения задаются протоколом (`LlmAPIType`: `completions`, `responses`, `anthropic`), обязательным HTTP(S) `Base URL` и необязательными `Alias` и `API Key` в общем редакторе (`HttpConnectionsFeature` / `HttpConnectionEditorFeature`). Брендовые адаптеры, presets, специальные заголовки, эвристики по имени модели, ремонт битых ответов и нативные функции управления моделями (Ollama, LM Studio, OpenRouter, oMLX, Grok и др.) удалены; при обновлении схемы V5 → V6 прежние HTTP LLM-подключения (`ollama`, `openAICompatible`, `anthropic`) и их выбор удаляются без обращений к Keychain, а новые подключения создаются пользователем вручную.

`LlmCapabilityFactory.live` создаёт для `.http` провайдер `HttpLlmCapability` на базе неизменённой `AnyLanguageModel` 1.4.1. Генерация работает **только полными JSON-ответами без streaming/SSE**; неожиданный SSE-ответ завершается явной ошибкой протокола. Если предыдущий ход беседы уже публикует финал, `LlmSession.runHttpTurn` дожидается записи и только затем запускает `generate`. Внутри него `prepareInferenceRequest` переводит беседу в `.streaming` и читает историю, а `StatelessPromptContext.prepare(request:session:)` собирает `PromptEnvelope`. Так предыдущий ответ попадает в контекст нового хода.

`HttpLlmCapability.complete(_:executeTool:)` передаёт текущий запрос отдельно от `Transcript`. SDK ведёт генерацию и раунды инструментов; Valdis исполняет каждый вызов через `ConversationToolExecution` / `ToolExecutorClient`.

При смене провайдера `LlmSession.teardown()` закрывает старую сессию для новых ходов. При удалении беседы `discardHttpTurns(for:)` затрагивает только эту беседу. Обе операции отменяют незавершённую генерацию и дожидаются уже начатой публикации. Ход, вытесненный до публикации, не меняет состояние нового ответа. Это проверяют [тесты локального хода](../ValdisTests/v2/Conversations/LocalMessageFacetTests+Http.swift) и [тесты через WebSocket](../ValdisTests/RealtimeRoutesHttpTurnTests.swift).

`HttpLlmCapability.listModels` использует тот же авторизованный транспорт, что и генерация. Пути считаются относительно Base URL с сохранением префикса:

| API | Запрос списка | Страницы |
|---|---|---|
| `completions`, `responses` | `GET models` | Один ответ `data` |
| `anthropic` | `GET v1/models` | Пока `has_more`, следующий запрос передаёт `last_id` как `after_id` |

Список сохраняет ID и порядок сервера. Без метаданных поддержка изображений и инструментов остаётся `.unknown`; для Anthropic явный `capabilities.image_input.supported` задаёт только поддержку изображений. Ошибка HTTP, битый список или некорректный курсор дают `AppError` без смены выбранной модели и без запроса к нативному endpoint. [Проверки списка моделей](../ValdisTests/v2/HttpLlmModelListingTests.swift) используют тестовый транспорт и in-memory хранилище.

**Системная роль Anthropic:** в `AnyLanguageModel 1.4.1` ([PR #433](https://github.com/huggingface/AnyLanguageModel/pull/433), [upstream #431](https://github.com/huggingface/AnyLanguageModel/issues/431)) инструкции отправляются в верхнеуровневом поле `system` без дублирования в `messages`; проверено тестом `testAnthropicSendsInstructionsInTopLevelSystemWithoutDuplicatingUserMessage` в [HttpLlmCapabilityTests.swift](../ValdisTests/v2/HttpLlmCapabilityTests.swift).

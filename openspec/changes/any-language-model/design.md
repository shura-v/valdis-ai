# Design

## Текущее состояние после отката 2026-11-16

Пользователь установил полный запрет на патчи сторонних библиотек и потребовал откатить применённую правку. AnyLanguageModel возвращён к неизменённому upstream **1.3.0**, revision `194d948d2dac46d19db69795b64ba46c8e33061a`: reverse apply выполнен после побайтной проверки соответствия сохранённому patch, `git status`, обычный и staged diff чистые, read-only permissions четырёх файлов восстановлены. EventSource checkout также чистый. Оба сохранённых dependency patch-файла удалены; инструкции повторного применения ниже сняты.

**Gate 1.4 не принят.** Результаты 5/5 и 15/15 ниже — история испытаний модифицированного SDK, не подтверждение неизменённого upstream. После отката сборки/tests не запускались. Реализация 2.1–2.2 и reproducer-тесты сохранены; новые runtime/UI/schema не активированы, пользовательский store не менялся. Текущий шаг — закрепить documentation-first и разобрать интеграцию по публичным контрактам неизменённого SDK; новый способ интеграции не реализуется. Исторические разрешения на патчи утратили силу. Публичный контракт `.stop`, место SDK в tool loop и partial JSON требуют пересмотра подхода; требования приложения автоматически не ослабляются.

## Context

Мотивация и полный scope — в [proposal.md](proposal.md); наблюдаемое поведение — в [http-llm-generation](specs/http-llm-generation/spec.md). Этот документ заменяет прежний план сохранения брендовых capabilities: UI, миграция и удаление их runtime-путей входят в текущий change.

Существующие владельцы, которые сохраняются:

- `ProviderInstance` и `ProviderSnapshot` описывают подключение; `RoleSelection` хранит активный instance/model и параметры, `LastResource` — выбор ресурса. `LastInstance` хранит вспомогательный выбор по `ProviderKind`.
- `LlmCapabilityFactory` создаёт runtime; `PromptEnvelope` задаёт подготовленный контекст. `InferenceRunner+ToolLoop` исполняет инструменты и продолжает ответ через `ToolLoopContinuingLlmCapability`.
- `LlmResponseEventStreamBuilder` / `ProviderToolCallEventBridge` представляют события приложения. Их `AsyncStream` не означает сетевой streaming и не требует SSE.
- `AppMigrationPlan` содержит схемы V1–V5. Исторические схемы ссылаются на текущий `ProviderInstance.self`, поэтому изменение его формы требует фиксации прежних schema-моделей, а не только добавления поля в живой класс.

Исследован AnyLanguageModel **1.3.0**, commit `194d948d2dac46d19db69795b64ba46c8e33061a`. Его публичный `respond` поддерживает полные ответы, `ToolExecutionDelegate.stop` останавливается до исполнения tools. При этом обнаружены ограничения выдачи leading text и Responses reasoning при внешнем продолжении; исходники не заменяют проверку fixtures.

## Goals / Non-Goals

**Goals:** один API-based HTTP runtime и редактор, сохранение пользовательских данных, отсутствие app-level vendor policy, non-streaming обработка полного результата, прежние владельцы истории/tools/lifecycle.

**Non-Goals:** SSE/token streaming, native model management, vendor detection, второй persistent transcript, SDK-owned tool loop, собственный agent framework, универсальный обход приватных SDK metadata. Advanced UI для произвольного JSON/thinking и новые механизмы загрузки моделей не добавляются: расширяемость проверяется на generation-входе.

## Decisions

### 0. Неизменённый SDK — источник истины; сначала документация и примеры

Локальный read-only источник для изучения библиотеки — `/Users/super/git/AnyLanguageModel`. Её документированные публичные контракты определяют поведение SDK; наша интеграция адаптируется к ним. Полный запрет на патчи сохраняется без исключений: изучение документации не открывает путь к изменению source/manifests, patched fork/vendor copies или build-time patching.

Перед любым решением, реализацией либо объявлением SDK blocker:

1. Определить подключённые версию/revision из `Package.resolved`; сверить документацию и примеры с этой версией. HEAD пользовательского клона не считать автоматически равным pin и не переключать/изменять clone ради проверки. Сейчас pin — 1.3.0 / `194d948d2dac46d19db69795b64ba46c8e33061a`; clone HEAD — `8b0d698`, поэтому version alignment проверяется явно.
2. Сначала прочитать соответствующие разделы `README.md` и приведённые там примеры; затем публичные API contracts и релевантные upstream examples/tests. Для tool loop точки входа — `README.md` (tool execution/delegates/stopping), `Sources/AnyLanguageModel/ToolExecution.swift`, `Tests/AnyLanguageModelTests/ToolExecutionDelegateTests.swift` и `Tests/AnyLanguageModelTests/StoppedToolCallReplayTests.swift`. Одного поиска по исходникам или собственного failing fixture недостаточно.
3. До реализации записать здесь проверенные version/revision, пути/имена примеров, ожидаемую семантику публичного API и выбранный способ интеграции. В частности, сверить `.stop`, `.provideOutput`, lifecycle/continuation и partial JSON с их штатным назначением; не требовать от одного API поведения другого.
4. При несовпадении сначала пересмотреть предположение или способ использования SDK в приложении. Непокрытый контракт приложения явно вынести на согласование; не менять библиотеку, не объявлять её документированное поведение дефектом и не ослаблять требования автоматически.

Прежний вариант `respond + stop` в разделах 4–5 ниже — **непринятая интеграционная гипотеза**, а не предписание менять SDK. Документация прямо описывает пустой результат `.stop`, даже если до tool calls был текст. Самостоятельно созданные fixtures не переопределяют этот контракт. Выбор публичного пути продолжения требует описанной сверки до возобновления реализации; `.provideOutput` остаётся кандидатом, а не уже принятой интеграцией.

### 1. Общий HTTP kind и отдельный API type

В существующем `ProviderKind` заменить HTTP-ветви `ollama`, `openAICompatible`, `anthropic` одним `.http`; сохранить реальные non-HTTP виды `serverBacked`, `apple`, `whisper`, `ttsKit`. Добавить `LlmAPIType` с `completions`, `responses`, `anthropic`. Это разные признаки: способ исполнения и wire protocol; превращать все виды провайдеров в HTTP API enum нельзя.

Расширить существующий `ProviderInstance` строковым `apiTypeRaw`, а snapshot — соответствующим API type. Для non-HTTP instances поле пустое и не интерпретируется; для HTTP отсутствие/неизвестное значение даёт ошибку конфигурации, без подстановки completions. Остальные новые stored properties, если понадобятся для целевого контракта, имеют non-optional raw/default представление по правилам SwiftData.

`ProviderInstanceParams.openAICompatibleKind` и `paramsData`, единственная текущая задача которых — брендовый discriminator, после миграции удаляются вместе с пустым params-контрактом и его consumers. API type не помещается в старый brand marker. `metadataJSON` остаётся общей модельной частью, но устаревшие HTTP discovery/brand данные очищаются адресно.

Обновить фабрики, repositories, snapshots и общие switches. Для `.http` connection type остаётся `.http`, conversation authority — локальный runtime, storage kind — `.remote`, как у существующих API-only подключений. Это не превращает HTTP endpoint в `serverBacked` и не меняет single-writer/client-server контракт. Старые raw brands разрешены только в исторической схеме, миграции и её fixtures; существующие пользовательские aliases и непрозрачные Keychain refs переименовывать не нужно.

Альтернатива — сохранять прежние kinds и менять только подписи — оставляет скрытые брендовые ветви и не выполняет задачу.

### 2. Один HTTP runtime вместо старых adapters

Ввести `HttpLlmCapability`, реализующий существующий capability/tool-continuation контракт. Он владеет текущими response tasks и transient continuation state. Преобразование prompt/SDK result и стандартный model listing можно вынести в файлы/extensions по их ответственности; отдельная иерархия capabilities или dispatcher по брендам не нужна.

`LlmCapabilityFactory` создаёт этот runtime по `.http` и валидированному API type:

| API Type | AnyLanguageModel model | Generation path относительно Base URL | Models path |
|---|---|---|---|
| `completions` | `OpenAILanguageModel(apiVariant: .chatCompletions)` | `chat/completions` | `models` |
| `responses` | `OpenAILanguageModel(apiVariant: .responses)` | `responses` | `models` |
| `anthropic` | `AnthropicLanguageModel` | `v1/messages` | `v1/models` |

Сохранить реальные URL conventions SDK: OpenAI API base обычно заканчивается `/v1`, Anthropic base — серверный prefix, поскольку SDK сам добавляет `v1/messages`. Например, первые два используют `https://example.test/proxy/v1`, третий — `https://example.test/proxy`. Это правило протокола, а не hostname/brand detection. В UI дать короткую English-подсказку пути; ничего не дописывать по догадке в произвольный сохранённый адрес. Проверить prefix и trailing slash fixtures.

Один transport boundary обеспечивает injectable HTTP, общий timeout и optional-key headers. Для всех HTTP LLM использовать единый generation timeout **600 секунд**, уже применявшийся к локальной генерации; удалить разницу 60/600 по бренду. Не добавлять новый timeout UI. Сохранять стандартные headers выбранного API; удалить app-level `HTTP-Referer`, `X-Title` и брендовые добавки. При отсутствующем ключе убрать пустой `Authorization`/`x-api-key`, который SDK иначе создаёт; ошибку чтения заданного секрета не превращать в отсутствие ключа.

Полный removal surface:

- `OllamaLlmCapability`, `OllamaPromptBuilder`, `OllamaChatResponse` и связанные helpers: native `/api/chat`, `/api/tags`, `/api/show`, `/api/generate`, unload/keep_alive, native options и текстовое восстановление tool calls.
- Старые `OpenAICompatibleLlmCapability`, `AnthropicLlmCapability` и их SDK-specific generation helpers после переноса общего полезного поведения.
- `OpenAICompatibleLlmCapability+LMStudio`, `+OMLX`, `+OpenRouter`, старый `+ModelListing`: `/api/v1/models`, `/models/status`, proprietary capabilities, owner filters, приоритеты model IDs, relaxed response repair и искусственные success/error messages.
- Брендовые sections в `ProviderDefaults`, bootstrap/seeds в `SelectionBootstrapper` и `+OpenAICompatible`, setup features/views, видимость по бренду/платформе и старые token-required/local-kind правила.
- Неиспользуемые contracts/imports/package references и тесты именно удалённого поведения. Ценные тесты history/images/tools/errors перенести на общий контракт, а не удалить вместе с adapter.

Совместимый сервер с названием Ollama или LM Studio обслуживается обычным API-путём. Native load/unload/status не эмулируются. Требуемые общим capability lifecycle операции освобождают только app-owned ресурсы и не заявляют выгрузку модели с удалённого сервера.

### 3. Стандартное получение моделей

В исследованном SDK готовый model-listing API не установлен. Для этих небольших GET-запросов переиспользовать существующий HTTP transport/URLSession и пригодные части текущего стандартного Anthropic listing; второй SDK ради списка не нужен.

Парсить стандартный ответ выбранного API, включая его pagination, и возвращать исходные model IDs. `display_name`, если это поле протокола, можно использовать как подпись; иначе отображать ID. Порядок/фильтры UI не должны зависеть от `owned_by`, имени сервера или заранее любимой модели. Ошибки HTTP/JSON, в том числе отсутствие `/models`, дают `AppError`; native probe, hardcoded models, автоматическая замена выбора и fallback parsing исключены.

Отсутствующие image/tool metadata дают существующее tri-state значение `.unknown`, без фиктивного `.supported` или `.unsupported`. Удалить брендовые metadata-запросы и переносить только общую семантику проверок поддержки. Новый cache или reuse-short-circuit не добавлять. Удалённые серверные функции не сохранять за скрытым флагом.

### 4. Один полный ответ, инструменты исполняет приложение

Использовать публичный `model.respond(within:to:generating:includeSchemaInPrompt:options:)` с `String` и подготовленным `LanguageModelSession(transcript:)`. `streamResponse` не используется даже как обход ограничения `respond`. Сетевой запрос должен явно оставаться non-streaming; SSE в ответе — ошибка протокола, а не повод переключить parser.

`ToolExecutionDelegate` возвращает `.stop` до исполнения инструментов. SDK tools содержат только descriptions/JSON-schema из `ToolDefinitionDTO`; они не получают executors, а неожиданный `call` завершается контролируемым `AppError`. Схемы, IDs, имена и JSON arguments не упрощаются и не восстанавливаются эвристикой.

Полный текст и calls преобразуются в существующие provider results/события приложения. В конце tool-шага выдаётся `.toolLoopRequired`, финальный ответ — `.completed`; не добавлять token deltas/SSE snapshots. Внутренний `AsyncStream<InferenceEvent>` сохраняется ради lifecycle, клиентской доставки и tool loop.

`PromptEnvelope`, history и attachments остаются исходными данными нового ответа. Resolver/encoders переиспользуются; ассоциация изображений с сообщениями сохраняется. SDK entries хранятся только в пределах `responseID` для продолжения. Реальные tool results добавляются с исходными IDs, без повторного user prompt и второго источника истории. `ToolExecutionRound` сам не содержит полного signed thinking: необходимые публичные SDK entries должны сохраняться без потери.

Отсутствующий output или потеря continuation state дают `AppError` до HTTP-запроса: SDK иначе подставляет `The tool call was not executed.`. Завершение, отмена и ошибка, включая остановку runner на tool error/timeout, освобождают transient state; промежуточный `.toolLoopRequired` сохраняет только состояние текущей операции. Не вводить `connectionId` или новый registry сессий.

`extraBody` передаёт дополнительные generation-параметры с сохранением JSON types и вложенности. Explicit options заменяют соответствующие generation defaults. Конфликт с `stream`, выбранной моделью, подготовленным контекстом или tool definitions отклоняется, а не silently overrides управляющие поля. Thinking/effort задаются явно средствами протокола, без model-name heuristics; reasoning не становится final answer, reasoning-only без calls — явная ошибка. UI произвольных extensions/effort в этом change не добавляется.

### 5. Проверить ограничения non-streaming SDK до переключения

Первые fixtures проверяют публичный **non-streaming** API до доменной миграции и замены рабочих adapters:

1. **Leading text + tool calls:** исследованный `respond` при `.stop` возвращает пустой String; текст до calls хранится во внутреннем metadata. Требование сохранить текст остаётся. Проверить доступность результата через публичный контракт; не читать private Codable keys и не включать streaming.
2. **Responses reasoning replay:** внутри собственного SDK loop raw output сохраняется в `inFlightMessages`, но после `.stop` все необходимые reasoning items в публичных entries не подтверждены. Второй запрос с реальным tool output должен сохранить их.
3. **Полный JSON/error contract:** plain answer, несколько calls, invalid/truncated JSON, provider error, HTTP 401/403 и неожиданное SSE должны давать правильный результат или явный `AppError` без synthetic success.

Если хотя бы обязательный контракт не выполняется на 1.3.0, сохранить минимальный reproducer и **остановиться до переключения runtime, удаления adapters и миграции пользовательских данных**. Следующий шаг — разобрать выбранную границу публичного API и согласовать способ интеграции или выбор неизменённой библиотеки. Патчи зависимостей полностью запрещены. Собственный протокольный обход, передача loop библиотеке и снижение требований не подразумеваются. Известное ограничение — результат эксперимента, но не успешная приёмка change.

### 6. Общий modal editor

Переиспользовать текущие TCA clients/repositories, presentation и pattern `CapabilitySetupView`. HTTP section показывает общий список; строка содержит alias, если он задан, и Base URL, edit/delete справа. Пустой alias не подменять названием бренда.

Один editor работает для create/edit: `Alias` — text, `API Key` — secure, `API Type` — три протокола, `Base URL` — обязательный HTTP(S) URL. Для create пользователь явно выбирает API; не подставлять брендовый default endpoint. Draft не пишет в persistence до Save; Cancel ничего не меняет. При edit различать unchanged/replace/remove secret, чтобы пустое отображение secure field не удаляло существующий ключ. Явное удаление ключа — действие внутри editor, а не новый провайдерный auth mode.

Save использует прежний connection ID, сохраняет выбранную модель и параметры; несовместимость после изменения API/адреса показывается явно, без автоматической замены модели. Активное подключение обновляется через существующий lifecycle: teardown A → connect B, без параллельных SDK sessions. Для Delete сохранить подтверждение и очистить только связанные selection/secret; другой provider автоматически не активировать.

Удалить брендовые setup features и платформенные brand restrictions. Общие ограничения реального on-device/client-server режима, включая loopback guard, не ослабляются. UI copy остаётся English.

### 7. Сохраняющая миграция схемы

Добавить версию V6 и custom V5 → V6 в существующий `AppMigrationPlan`. Зафиксировать прежние определения затронутых моделей для V1–V5, включая старое optional `paramsData`, defaults и raw fields. Исторические schemas должны сохранить прежнее описание/checksum; новый `apiTypeRaw` и удаление legacy fields принадлежат только V6. Проверять настоящий persistent-store переход, а не один pure mapping.

Миграция обрабатывает **только HTTP LLM** instances по старым raw values:

| Старое подключение | Новый kind | API Type | Адрес |
|---|---|---|---|
| `anthropic` | `http` | `anthropic` | прежний эффективный Anthropic base/prefix |
| `openAICompatible` с любым старым brand marker | `http` | `completions` | прежний эффективный API base/prefix |
| `ollama` | `http` | `completions` | прежний server prefix, преобразованный в compatible API base `/v1` |

До удаления `paramsData` прочитать legacy brand marker и материализовать прежние известные implicit URL defaults. Таблица прежних URL остаётся только в миграции, не в runtime. В custom stage использовать старую модель для данных, которых больше нет в V6, затем завершить преобразование новой формы. Невалидное/неизвестное исходное состояние не исправлять угадыванием: явная ошибка миграции, без удаления store. URL conversion проверяется на prefixes, trailing slash и повторном открытии; не дублировать `/v1`.

Сохраняются `ProviderInstance.id`, label, keychainRef, сам Keychain secret, `RoleSelection.instanceId/resourceID/paramsJSON`, `LastResource`, история и вложения. Keychain refs с прежним брендом — непрозрачные стабильные ключи: их не переименовывать и секреты не перезаписывать. Новая runtime auth policy читает уже настроенный secret независимо от прежнего local/required brand flag; только действительно отсутствующий ключ означает anonymous access.

Для общего HTTP списка активный выбор берётся из `RoleSelection`, поэтому старые brand-scoped HTTP `LastInstance` hints больше не нужны и удаляются после сохранения активных references. Non-HTTP `LastInstance` остаются. Удалить только устаревшие HTTP brand/discovery metadata и `openAICompatibleKind`; не очищать полезные параметры модели, историю или весь Keychain. Bootstrap после миграции не должен снова создавать брендовые подключения или сбрасывать выбор.

Старая модель Ollama сохраняется по ID; её совместимость с completions не гарантируется. Ошибка должна быть видимой, без удаления настройки, подмены модели или native fallback. Смешанный rollout и совместимость со старой версией приложения не проектируются: установка single-user, миграция запускается перед чтением новых snapshots.

### 8. Зависимости и инструменты проверки

Подключить точную AnyLanguageModel 1.3.0 с единственным optional trait `AsyncHTTPClient`, явно согласованным после обнаружения конфликта conditional imports с существующей зависимостью Vapor. MLX/Llama/CoreML остаются выключенными. Trait также включает AsyncHTTPClient backend обязательной зависимости EventSource. Обязательные transitive dependencies/macros остаются; выключенные optional traits не обещают нулевых загрузок при package resolution. После переноса всех generation/listing callers удалить MacPaw/OpenAI, SwiftAnthropic и только действительно неиспользуемые transitive references.

Сторонние package products подключаются только к host target `Valdis`. `ValdisTests` использует их через `Allow Testing Host Application APIs`, `TEST_HOST` и `BUNDLE_LOADER`; отдельные package/product dependencies и сторонние frameworks/libraries в тестовый target не добавляются. Прямой Swift `import` в fixture не требует повторной линковки продукта. Это правило закреплено в `AGENTS.md` после исправления первоначальной интеграции.

Swift 6.3 — compiler/toolchain; `SWIFT_VERSION = 6.0` остаётся Swift 6 language mode. Сохранить app targets macOS 15 / iOS 18. SDK-типы изолировать внутри HTTP capability, app DTO оставлять на внешних границах; не добавлять app-level `@unchecked Sendable` ради компиляции. Внешние ошибки преобразуются в `AppError` у ближайшей границы.

## Risks / Trade-offs

- **Выбранный `.stop` не даёт leading text или required reasoning для внешнего продолжения** → fixtures блокируют переключение; нужно разобрать публичный контракт и границу интеграции. Патчи SDK запрещены.
- **Стандартный API не даёт native model list/metadata/unload** → осознанно убрать эти функции, показывать `.unknown`/явную ошибку; не возвращать branded probes под другим именем.
- **Смена schema повредит старый store или выбранную модель** → frozen legacy shapes, persistent V5→V6 fixtures, сохранение IDs/Keychain refs, повторное открытие и отсутствие reset fallback.
- **Неподдерживаемый endpoint либо прежний model ID после миграции** → сохранить настройки и показать `AppError`; не обещать совместимость любого сервера и не добавлять специальные Ollama fixes.
- **Общие consumers заденут non-HTTP providers** → ограничить их изменения HTTP kind, проверить Apple/client-server/STT/TTS selections и loopback invariant.

## Migration Plan

1. После отдельной команды на реализацию подключить SDK и подготовить non-streaming contract fixtures в текущей ветке. На проверки нужен отдельный запрос; без успешного результата первый gate не пройден.
2. После gate реализовать целевые domain/runtime/listing, миграцию и UI проверяемыми инкрементами. Перед каждым широким этапом зафиксировать затрагиваемые подпункты; не запускать пользовательскую миграцию как побочный эффект разработки.
3. Проверить миграцию на отдельном fixture-store с существующими подключениями/выборами и secret adapter. Запуск приложения на пользовательском store — отдельное разрешённое действие, с заранее согласованной резервной копией; текущий planning ничего не мигрирует.
4. Переключить фабрику и удалить старые adapters/SDK/brand rules после соответствующих проверок. Старый путь допустим только как временно ещё не заменённый код этапа, без runtime fallback; в конечном результате его нет.
5. Итоговая сборка и tests — через Xcode в рамках явного разрешения пользователя пройти все checklist gates. После каждого выполненного пункта — актуальные чекбоксы/changelog и отдельный Conventional Commit. Автоматического downgrade store нет; возврат старой версии после миграции требует восстановления согласованной backup и отдельного решения. Архивирование и публикация не разрешены текущей командой.

## Состояние этапа 2

Пункт 2.1: добавлены `LlmAPIType`, подготовленный `ProviderKind.http` и `HttpLlmCapability.Configuration` с обязательным HTTP(S) адресом. SDK model выбирается только по API type. Обновлены общие exhaustive switches и два test helpers; прежние non-HTTP ветви сохранены. Новые подключения не создаются, рабочая фабрика и schema не переключены. Реализация capability methods/events относится к 2.2–2.4, временные заглушки этих методов не добавлялись.

Xcode run `/tmp/valdis-alm-step21-final.tajNtu/Step21.xcresult`: **9 passed / 0 failed / 0 skipped**, exit 0 за 16.5 s. Это пять SDK contract tests и четыре проверки нового API-based configuration/model selection, включая отказ invalid Base URL без default endpoint. Два предыдущих запуска были прерваны сообщениями пользователя; отдельный compile run выявил и позволил обновить два exhaustive test switches. Живые endpoints и пользовательский store не использовались.

Пункт 2.2: `HttpLlmCapability.respond` выполняет один full-JSON шаг через свежий SDK transcript и stop delegate; `HttpLlmTransport` задаёт единый timeout 600 s и auth только по API type. Пустой credential ref не читает Keychain и не создаёт пустые auth headers; отсутствующий/недоступный настроенный secret даёт `credentialUnavailable`. HTTP 401/403 возвращаются без anonymous retry. Generation extensions декодируются в SDK JSONValue, сохраняют Int выше 2^53, null/bool/arrays и protocol-native thinking; model/context/tools/stream/основные params переопределять нельзя. Используются существующие LLMParams defaults; явные значения не округляются и не ограничиваются по model name.

Xcode run `/tmp/valdis-alm-step22-final.YIwVtN/Step22.xcresult`: **15 passed / 0 failed / 0 skipped / 0 expected failures**, exit 0 за 25.1 s, runtime warnings отсутствуют. Покрыты prefix/trailing slash всех API, optional/normalized keys, явные params, typed extensions, invalid input и управляющие поля, 401/403/Keychain отказ, invalid JSON и неожиданный SSE. Рабочие factory/schema/UI и пользовательский store не переключались. Первый полный build также показал существующий concurrency warning в `MCPServerRowView.swift:81` и прежние LogHandler/maxTokens deprecations вне нового HTTP-кода; финальный incremental build не добавил новых diagnostics. Живые endpoints и точный Swift 6.3 не проверялись.

Параллельные поручения 2.5 и 3.1 запускались в двух managed worktree, но оба child завершились до работы: отсутствует required child extension `billion-context/dist/agent/pi-native.js`. Изменений/результатов для интеграции нет; workflow `cd5c1eda-f71c-4dc6-94c7-4cb24fd79c77` failed, worktree очищены. Эти пункты остаются открытыми; другой execution mode не использовался. Основной независимый участок 2.2–2.4 выполняется родителем.

### Новый blocker 2.3: partial JSON parser в завершённых tool calls

До переноса prompt/tools/images добавлены два минимальных reproducer-теста `ValdisTests/v2/HttpLlmToolArgumentsTests.swift`. Внешний HTTP body — корректный полный JSON; только строка `arguments` усечена: `{"city":"Paris"`. И completions, и responses возвращают успешный `call_1` с arguments `{"city":"Paris"}`. Tool не исполняется, дополнительного HTTP-запроса нет, но требуемый `AppError` отсутствует.

Причина в SDK `Sources/AnyLanguageModel/Models/OpenAILanguageModel.swift:2263–2265`: `toGeneratedContent(_:)` вызывает `GeneratedContent(json:)`. В `Sources/AnyLanguageModel/GeneratedContent.swift:179–196` этот публичный initializer намеренно завершает partial JSON через `JSONCompleter` и, если это не удаётся, превращает вход в string. Это документированный контракт partial-content API. Несовпадение с прежним предположением о strict JSON decoding требует сначала сверить штатный tool path по документации и примерам, а затем согласовать нашу интеграцию; оно не разрешает менять поведение SDK. App не получает исходную строку после этого преобразования, поэтому проверка уже преобразованного transcript не доказывает корректность исходного JSON.

Xcode run `/tmp/valdis-alm-step23-arguments.ncGkon/Step23.xcresult`, `tests.log` / `summary.json` рядом: **15 passed / 2 failed / 0 skipped / 0 expected failures**, exit 65 за 24.3 s, runtime warnings отсутствуют. Обе ошибки: `Truncated full-response tool arguments must fail, not become ["{\\"city\\":\\"Paris\\"}"]`. Прежние SDK contract и generation tests проходят. Fixture failures не подавлены.

По stop-правилу пользовательского поручения 2.3 не отмечен выполненным; следующие зависимые работы остановлены. Ранее предложенный strict-decoding patch не применялся и теперь запрещён вместе с любыми библиотечными патчами. Разбирается корректность использования публичного partial initializer в нашей интеграции. Новый app-level parser/repair, streaming workaround и fallback не добавлялись. Рабочая фабрика/schema/UI и пользовательский store по-прежнему не переключались.

## Состояние этапа 1

Подготовлен в ветке `experiment/any-language-model`:

- `Valdis.xcodeproj/project.pbxproj`: exact AnyLanguageModel 1.3.0 подключена только к host target `Valdis`; дублирующая зависимость `ValdisTests` удалена пользователем в Xcode. После отдельного согласования включён только optional trait `AsyncHTTPClient`. Deployment targets и `SWIFT_VERSION` не изменены. После разрешённого resolution версия 1.3.0 (`194d948d2dac46d19db69795b64ba46c8e33061a`) зафиксирована в `Valdis.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.
- `ValdisTests/v2/AnyLanguageModelContractTests.swift`: три проверки публичного leading text/call IDs/arguments после `respond + stop`, отдельные проверки Responses reasoning replay и Anthropic signed-thinking replay с двумя реальными tool outputs.
- `ValdisTests/v2/AnyLanguageModelFixtures.swift`: полные JSON-ответы и конечный recording transport без сети. Неожиданный дополнительный запрос или исполнение SDK tool дают `AppError`. `AsyncStream<Data>` здесь — контейнер одного готового JSON body для публичного `HTTPTransport`, а не SSE/token streaming.

Тесты вызывают только публичный API SDK и переносят возвращённые entries без чтения приватных metadata. Внешний tool loop представлен добавлением реальных outputs к сохранённому transcript; продолжение не добавляет user prompt. Для Anthropic допускаются как объединённые, так и отдельные user messages с tool results: проверяются сами outputs/signatures, а не способ упаковки сообщений.

### Исторический gate с SDK patch — приёмка отменена

По прежнему разрешению применялся `AnyLanguageModel-1.3.0-nonstream-tool-continuation.patch` к revision `194d948d2dac46d19db69795b64ba46c8e33061a` (1.3.0). Он менял четыре source files, а не package manifest. После текущего запрета правка отменена и patch-файл удалён; ниже сохранён только исторический результат:

- String-результат `respond + stop` сохраняет leading text для Chat Completions, Responses и Anthropic; остальные stopped-content types сохраняют прежний контракт.
- Responses reasoning сохраняется в публичных `Transcript.Reasoning` entries и возвращается библиотекой только в Responses на исходный host. Opaque item хранится JSON-строкой, чтобы не терять integer precision при преобразовании через `GeneratedContent`.
- App/fixtures переносят публичные entries целиком, не читают внутренние metadata keys и не используют streaming. Публичные signatures thinking Anthropic сохраняются прежним SDK-путём.

Неизменённые пять tests прошли через Xcode: **exit 0, 20.3 s, 5 passed / 0 failed / 0 skipped / 0 expected failures / 0 runtime warnings**. Bundle — `/tmp/valdis-alm-stage1-sdkpatch.Ay4rNZ/Stage1.xcresult`, полный лог `tests.log` и `summary.json` в той же директории. Есть прежние deprecated-default `LogHandler.log(event:)` warnings в двух соседних test helpers и AppIntents metadata warning; новых Swift 6 concurrency diagnostics нет. Живые endpoints и точный compiler 6.3 не проверялись, фактический compiler — Swift 6.4.2.

Историческая проверка чистых файлов через `git archive HEAD` и побайтное сравнение выполнялась в `/tmp/valdis-alm-patch-replay.lM4xTG/`. Она подтверждала только воспроизводимость эксперимента, а не совместимость неизменённого SDK. `Package.resolved` source diff не содержал. После запрета patch снят; повторное применение и доставка patched dependency исключены. **Gate 1.4 снова открыт; этот исторический прогон не разрешает дальнейший cutover.**

### История исправления hosted-test интеграции

Первоначальное подключение SDK одновременно к `Valdis` и `ValdisTests` было ошибкой интеграции агента. Оно переводило общие SwiftPM products в `EventSourcedynamic-product` / `AnyLanguageModeldynamic-product`, где и возникали описанные ниже ошибки линковки. Существующий app binary содержал нужные символы статически; успешную сборку приложения нельзя было приравнивать к результату fixtures. Пользователь удалил дублирующую зависимость тестового target; сейчас его Frameworks build phase пуст, package products подключены только к `Valdis`.

До поведенческого patch hosted-test конфигурация **собиралась без патчей SDK**. Исторический эксперимент EventSource не требовался: ошибки линковки устранены исправлением target ownership. Его checkout чистый, сохранённый patch-файл теперь удалён. Последующий эксперимент с source patch AnyLanguageModel также отменён; история приведена выше.

После удаления дублирующей зависимости Xcode дошёл до компиляции fixtures. В пользовательском запуске от **2026-11-15 23:56:15** (`.dia` от **23:57:27**) были ошибки прямого доступа к HTTPTypes и соответствия `HTTPTransport`. По отдельному разрешению исправлены только:

- `AnyLanguageModelContractTests.swift`: добавлен `import HTTPTypes`, как уже было в файле transport fixture.
- `AnyLanguageModelFixtures.swift`: callback `responseHandler` помечен `@concurrent`, чтобы соответствовать импортированному SDK contract при `SWIFT_APPROACHABLE_CONCURRENCY = YES` тестового target. Target settings и зависимости не менялись.

Исправленные файлы датированы **2026-11-16 00:02:02 / 00:02:07**, то есть позже compiler diagnostics. Первоначальная проверка через computer use показывала старый неуспешный запуск **Tests — Did not run**. Затем пользователь явно разрешил пройти весь checklist автономно, включая предусмотренные build/test gates, с отдельным коммитом после каждого выполненного пункта.

В lockfile сохранён Vapor **4.122.0 → 4.122.3** после пользовательского resolution. Ниже записаны завершённые прогоны до поведенческого patch, затем — прежние попытки сборки. На момент этих failures группа 2 не начиналась: blocker относился к публичному non-streaming контракту SDK, а не к линковке.

### Завершённый hosted-test прогон после исправлений

Первый запуск `/tmp/valdis-alm-stage1-hosted.sIGEb5/` был прерван сообщением пользователя до результата tests. Следующий запуск завершён без изменения исходников:

```sh
xcodebuild test -project Valdis.xcodeproj -scheme Valdis \
  -destination 'platform=macOS,arch=arm64' \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES EXCLUDED_ARCHS=x86_64 \
  -only-testing:ValdisTests/AnyLanguageModelContractTests \
  -resultBundlePath /tmp/valdis-alm-stage1-hosted-rerun.F2lxGa/Stage1.xcresult
```

**Exit 65, 17.8 s; сборка приложения, SDK и fixtures, а также линковка прошли. Выполнены все пять tests: 1 passed / 4 failed / 0 skipped / 0 expected failures.** `xcresulttool get test-results summary` не сообщает runtime warnings. Лог — `/tmp/valdis-alm-stage1-hosted-rerun.F2lxGa/tests.log`, summary — `/tmp/valdis-alm-stage1-hosted-rerun.F2lxGa/summary.json`.

| Fixture | Результат |
| --- | --- |
| `testCompletionsStopPreservesLeadingTextAndCallsWithoutExecutingTools` | Fail: `XCTAssertTrue failed - Leading text потерян публичным non-streaming respond + stop` |
| `testResponsesStopPreservesLeadingTextAndCallsWithoutExecutingTools` | Fail: та же потеря leading text |
| `testAnthropicStopPreservesLeadingTextAndCallsWithoutExecutingTools` | Fail: та же потеря leading text |
| `testResponsesContinuationPreservesReasoningAndRealToolOutputs` | Fail: reasoning items во втором запросе `[]`, ожидался `rs_1` с summary `Compare both cities.` и `encrypted_content: opaque-reasoning` |
| `testAnthropicContinuationPreservesSignedThinkingAndRealToolOutputs` | **Pass:** signed thinking, call IDs и реальные tool outputs сохранены |

В остальных assertions failures нет: SDK не исполнял tools и не отправлял лишних запросов; call IDs/arguments и реальные outputs проверены без synthetic output/дополнительного user prompt. Это подтверждение конкретных fixture-сценариев, а не совместимости с живыми endpoints.

Для отдельного коммита пункта 1.2 fixtures разделены по checklist: сначала сохранены три stop-сценария и общий transport/tool helper. Их отдельный Xcode прогон `/tmp/valdis-alm-step12.TE4hKJ/Step12.xcresult` завершился с **exit 65 за 20.1 s, 0 passed / 3 failed** исключительно на той же потере leading text. Компиляция/линковка прошли; `summary.json` в той же директории фиксирует 0 skipped/expected failures/runtime warnings. Продолжение Responses/Anthropic добавлено отдельным пунктом 1.3. После добавления выполнен полный повтор пяти tests: `/tmp/valdis-alm-step13.a3AhhQ/Step13.xcresult`, лог `tests.log` и `summary.json` в той же директории. **Exit 65 за 20.7 s, 1 passed / 4 failed**, те же четыре failures и отсутствие skipped/expected failures/runtime warnings. Финальные исходники fixtures побайтно совпадают с первым завершённым пяти-тестовым прогоном; разделение сделано только для отдельных коммитов 1.2 и 1.3.

На этом этапе gate 1.4 **не был пройден**. Сначала сохранены reproducer и результаты без ослабления контракта; затем получено отдельное разрешение на минимальный SDK patch. Его реализация и успешный повтор исходных пяти tests описаны выше.

### Разрешённый resolution и попытка запуска тестов

После явной команды пользователя выполнены:

1. `xcodebuild -resolvePackageDependencies -project Valdis.xcodeproj -scheme Valdis` — **exit 0**, AnyLanguageModel 1.3.0 зафиксирована. Активный Xcode: `/Applications/Xcode.app/Contents/Developer`; фактический compiler — Apple Swift **6.4.2**, выше минимального Swift tools 6.3 SDK. Точный toolchain 6.3 отдельно не проверялся.
2. Diff lockfile: добавлены AnyLanguageModel 1.3.0 и JSONSchema 1.3.1; EventSource обновлён **1.4.1 → 1.6.0**, swift-syntax изменён **603.0.2 → 602.0.0**. Остальные pins сохранены. Совместимость изменённых общих dependencies ещё не подтверждена сборкой.
3. `xcodebuild test -project Valdis.xcodeproj -scheme Valdis -destination 'platform=macOS,arch=arm64' ARCHS=arm64 ONLY_ACTIVE_ARCH=YES EXCLUDED_ARCHS=x86_64 -only-testing:ValdisTests/AnyLanguageModelContractTests -resultBundlePath /tmp/valdis-alm-stage1.PAJs5Q/Stage1.xcresult` — **exit 65** на `ComputeTargetDependencyGraph`, до компиляции и исполнения tests. Причина: `Macro “AnyLanguageModelMacros” from package “AnyLanguageModel” must be enabled before it can be used`. **0 из 5 тестов выполнено**; это блокировка доверия macro, а не результат SDK contract fixtures.
4. Проверка доверия не отключалась; файлы trust/fingerprints агент не изменял. На первом запуске требовалось явное разрешение macro в Xcode. Логи: `/tmp/valdis-alm-stage1.PAJs5Q/resolution.log`, `/tmp/valdis-alm-stage1.PAJs5Q/tests.log`; result bundle — `/tmp/valdis-alm-stage1.PAJs5Q/Stage1.xcresult`.

### Повтор после команды пользователя

Повторён тот же targeted `xcodebuild test`, новый result bundle — `/tmp/valdis-alm-stage1-retry.wMO72m/Stage1.xcresult`, лог — `/tmp/valdis-alm-stage1-retry.wMO72m/tests.log`. **Exit 65; 0 из 5 тестов выполнено.** Проверка доверия macro больше не блокирует сборку. Ошибка теперь в `SwiftDriver AnyLanguageModel`: `Unable to resolve module dependency: 'CSystem'`, `'CAsyncHTTPClient'` и C-модули NIO/Atomics/Numerics; сопутствует `Clang dependency scanning failure`.

Наблюдаемый механизм: SDK 1.3.0 проверяет `#if canImport(AsyncHTTPClient)` в `Sources/AnyLanguageModel/Shared/Transport.swift:7` и `Extensions/HTTPClient+Extensions.swift:1`, тогда как `Package.swift:105–109` подключает product только при включённом trait `AsyncHTTPClient`. В проекте этот пакет уже доступен через Vapor (`Package.swift:19,83`) и общую директорию Xcode products. Лог показывает импорт AsyncHTTPClient из AnyLanguageModel, но в target dependency graph SDK нет соответствующей зависимости и compiler не разрешает её C-модули. На этом запуске trait ещё был выключен.

### Согласованное включение AsyncHTTPClient и повтор

Пользователь разрешил включить только `AsyncHTTPClient` trait и повторить focused tests. В `Valdis.xcodeproj/project.pbxproj` добавлено `AsyncHTTPClient` в `traits` ссылки AnyLanguageModel; MLX/Llama/CoreML не включены. Версии пакетов и исходники fixtures/SDK не менялись. В SDK `makeDefaultTransport()` при доступном AsyncHTTPClient выбирает `HTTPClient.shared`; fixtures по-прежнему передают свой transport явно.

Тот же targeted `xcodebuild test` завершился с **exit 65; 0 из 5 тестов выполнено**. Лог — `/tmp/valdis-alm-stage1-trait.l18Cn3/tests.log`, result bundle — `/tmp/valdis-alm-stage1-trait.l18Cn3/Stage1.xcresult`. Предыдущий C-module blocker устранён: target graph AnyLanguageModel теперь содержит AsyncHTTPClient, SDK дошёл до компиляции Swift-файлов без прежних ошибок dependency scanning.

Новая остановка — линковка `EventSourcedynamic-product` из EventSource 1.6.0: `Undefined symbols for architecture arm64`, в частности `NIOHTTP1.HTTPMethod.init(rawValue: Swift.String) -> NIOHTTP1.HTTPMethod`, `NIOHTTP1.HTTPHeaders.add(name: Swift.String, value: Swift.String) -> ()` и `NIOHTTP1.HTTPResponseStatus.code.getter : Swift.UInt`. Это ошибка сборки зависимости, а не провал contract fixtures.

В EventSource `Sources/EventSource/EventSource+AsyncHTTPClient.swift:5` прямо импортируется NIOHTTP1, но `Package.swift` объявляет target dependencies только AsyncHTTPClient и NIOCore под этим trait. В команде линковки EventSource отсутствует NIOHTTP1. AnyLanguageModel передаёт включённый trait этой зависимости. Предположение, что включения одного trait достаточно для сборки всего графа, не подтвердилось. После этого прогона автоматические правки зависимостей и повторные сборки остановлены до отдельного решения пользователя.

### Согласованный manifest patch EventSource — исторический эксперимент

Текущая конфигурация использует чистый checkout. Patch-файл и команды повторного применения удалены после полного запрета библиотечных патчей. Эксперимент не являлся необходимым исправлением корректной host-only интеграции.

По отдельному разрешению пользователя в target `EventSource` добавлена одна product dependency `NIOHTTP1` из уже объявленного `swift-nio` с тем же условием `.when(traits: ["AsyncHTTPClient"])`. Изменены только пять строк `Package.swift`; поведение SDK, версии пакетов и app target dependencies не менялись.

База исторического diff — EventSource **1.6.0**, revision `bb4b61273b5a976bb571859c17f903ebc3439df1`. При эксперименте менялся только `Package.swift`; `git diff --check` и reverse check проверяли diff, не сборку. `Package.resolved` правку не содержал. Checkout с экспериментом был удалён через `x-clear`, затем сборка заработала на чистом SDK после устранения дублирующего linkage. Публикация fork/upstream и автоматический build hook не добавлялись.

### Повтор после manifest patch EventSource

По новой команде пользователя повторён тот же targeted `xcodebuild test` для пяти `AnyLanguageModelContractTests`. Лог — `/tmp/valdis-alm-stage1-patch.90b7rK/tests.log`, result bundle — `/tmp/valdis-alm-stage1-patch.90b7rK/Stage1.xcresult`. **Exit 65; 0 из 5 тестов выполнено.** Патч EventSource сохранился в checkout; его прежняя ошибка линковки устранена.

Новый blocker — линковка `AnyLanguageModeldynamic-product`: `Undefined symbols for architecture arm64`. В логе отсутствуют разрешённые символы `OrderedCollections.OrderedDictionary`, `NIOCore.ByteBuffer`/`TimeAmount`, `NIOHTTP1.HTTPMethod`/`HTTPHeaders`/`HTTPResponseStatus` и conformance `NIOCore.ByteBufferView : Foundation.ContiguousBytes` из `NIOFoundationEssentialsCompat`. Это по-прежнему ошибка сборки зависимости, а не результат fixtures.

Read-only проверка SDK 1.3.0 подтверждает прямые imports `OrderedCollections` в `Models/AnthropicLanguageModel.swift:8`, `Models/GeminiLanguageModel.swift:8`, `Models/OllamaLanguageModel.swift:7`, а `Extensions/HTTPClient+Extensions.swift:5–6` импортирует NIOCore/NIOHTTP1. В `Package.swift` SDK эти прямые product dependencies не объявлены; в команде линковки они также отсутствуют. Для Foundation conformance требуется отдельно уточнить нужный product перед исправлением, а не выводить его имя только из linker symbol.

Предположение, что проблема ограничивается manifest EventSource, не подтвердилось. Следующий шаг — согласовать целостную проверку зависимостей AnyLanguageModel и объём исправления; новые точечные патчи и повторные сборки не выполнялись. AnyLanguageModel checkout остался чистым; fixtures, app runtime и pins в этом прогоне не менялись. Приёмка 1.2–1.4 остаётся открытой.

### Очистка Xcode по команде пользователя

После отдельного подтверждения выполнен `x-clear` — удалена вся `/Users/super/Library/Developer/Xcode/DerivedData`; отсутствие каталога проверено. Патч `patches/EventSource-1.6.0-NIOHTTP1.patch` сохранён в репозитории, но checkout с применённой правкой удалён вместе с DerivedData.

По следующей отдельной команде пользователя выполнены resolution и тот же targeted `xcodebuild test` **на чистом кэше, без повторного применения патча**. Resolution завершён с exit 0; версии AnyLanguageModel 1.3.0 и EventSource 1.6.0 сохранены. Сборка завершилась с exit 65, **0 из 5 тестов выполнено**: вновь падает `EventSourcedynamic-product` с `Undefined symbols for architecture arm64` для NIOHTTP1 (`HTTPMethod`, `HTTPHeaders`, `HTTPResponseStatus`). Лог resolution — `/tmp/valdis-alm-stage1-clean.KxA45N/resolution.log`, тестового запуска — `/tmp/valdis-alm-stage1-clean.KxA45N/tests.log`, result bundle — `/tmp/valdis-alm-stage1-clean.KxA45N/Stage1.xcresult`.

Новый checkout EventSource чистый, revision `bb4b61273b5a976bb571859c17f903ebc3439df1`; сохранённый патч проходит только проверку применимости `git apply --check`, фактически не применялся. Ошибка EventSource воспроизводится после `x-clear`; устаревшая DerivedData не объясняет этот blocker. До линковки AnyLanguageModel этот прогон не дошёл, поэтому прежнюю ошибку SDK он отдельно не перепроверяет. Новые патчи/запуски не выполнялись; этап 1 остаётся непринятым.

Предварительные выводы по исходникам 1.3.0 (`194d948d2dac46d19db69795b64ba46c8e33061a`) подтверждены завершённым hosted-test прогоном выше: `Shared/StoppedResponse.swift` возвращает пустой String без публичного leading-text entry, а raw Responses reasoning остаётся в локальном `inFlightMessages` и не попадает в публичный transcript. Anthropic signed-thinking replay прошёл как положительный контроль.

`XCTExpectFailure`, streaming workaround и app-level private-metadata обход не добавлялись. Оба dependency patches отменены/удалены; checkouts AnyLanguageModel и EventSource чистые. Прежние fixtures с patch не подтверждают неизменённый upstream, поэтому этап 1 вновь не принят. После отката сборки/tests не запускались. Живые endpoints и точный toolchain 6.3 не проверялись; исторические прогоны выполнялись Swift 6.4.2. Runtime, настройки и пользовательский store не переключались.

# Design

## Текущее состояние после отката 2026-11-16

Пользователь установил полный запрет на патчи сторонних библиотек и потребовал откатить применённую правку. AnyLanguageModel возвращён к неизменённому upstream **1.3.0**, revision `194d948d2dac46d19db69795b64ba46c8e33061a`: reverse apply выполнен после побайтной проверки соответствия сохранённому patch, `git status`, обычный и staged diff чистые, read-only permissions четырёх файлов восстановлены. EventSource checkout также чистый. Оба сохранённых dependency patch-файла удалены; инструкции повторного применения ниже сняты.

**Статус:** HTTP-ход с внутренними раундами SDK выбран как цель; его приёмка открыта (раздел 5). Старые 5/5 и 15/15 получены с модифицированным SDK для другого способа интеграции. Сохранены конфигурация `.http`, transport, прототип `respond + .stop` и fixtures. Рабочая фабрика, UI, Apple-путь и пользовательская схема не переключены.

## Context

Мотивация и полный scope — в [proposal.md](proposal.md); наблюдаемое поведение — в [http-llm-generation](specs/http-llm-generation/spec.md). Этот документ заменяет прежний план сохранения брендовых capabilities: UI, миграция и удаление их runtime-путей входят в текущий change.

Точки интеграции до переключения:

- `ProviderInstance` и `ProviderSnapshot` описывают подключение; `RoleSelection` хранит активный instance/model и параметры, `LastResource` — выбор ресурса. `LastInstance` хранит вспомогательный выбор по `ProviderKind`.
- `LlmCapabilityFactory` создаёт runtime; `PromptEnvelope` задаёт подготовленный контекст. `InferenceRunner+ToolLoop` исполняет инструменты и продолжает ответ через `ToolLoopContinuingLlmCapability`.
- `LlmResponseEventStreamBuilder` / `ProviderToolCallEventBridge` представляют события приложения. Их `AsyncStream` не означает сетевой streaming и не требует SSE.
- `AppMigrationPlan` содержит схемы V1–V5. Исторические схемы ссылаются на текущий `ProviderInstance.self`, поэтому изменение его формы требует фиксации прежних schema-моделей, а не только добавления поля в живой класс.

Исследован AnyLanguageModel **1.3.0**, commit `194d948d2dac46d19db69795b64ba46c8e33061a`. Его публичный `respond` поддерживает полные ответы, `ToolExecutionDelegate.stop` останавливается до исполнения tools. При этом обнаружены ограничения выдачи leading text и Responses reasoning при внешнем продолжении; исходники не заменяют проверку fixtures.

## Goals / Non-Goals

**Goals:** один API-based HTTP runtime и редактор, сохранение пользовательских данных, отсутствие app-level vendor policy, non-streaming обработка полного результата, SDK управляет раундами одного HTTP-хода, приложение сохраняет историю, исполняет инструменты и управляет жизненным циклом ответа.

**Non-Goals:** SSE/token streaming, native model management, vendor detection, второй persistent transcript, перенос Apple с `InferenceRunner`, изменение WebSocket-протокола, отдельный `Runtime`-фасад или собственный agent framework, универсальный обход приватных SDK metadata. Advanced UI для произвольного JSON/thinking и новые механизмы загрузки моделей не добавляются: расширяемость проверяется на generation-входе.

## Decisions

### 0. Неизменённый SDK — источник истины; сначала документация и примеры

Локальный read-only источник для изучения библиотеки — `/Users/super/git/AnyLanguageModel`. Её документированные публичные контракты определяют поведение SDK; наша интеграция адаптируется к ним. Полный запрет на патчи сохраняется без исключений: изучение документации не открывает путь к изменению source/manifests, patched fork/vendor copies или build-time patching.

Перед любым решением, реализацией либо объявлением SDK blocker:

1. Определить подключённые версию/revision из `Package.resolved`; сверить документацию и примеры с этой версией. HEAD пользовательского клона не считать автоматически равным pin и не переключать/изменять clone ради проверки. Сейчас pin — 1.3.0 / `194d948d2dac46d19db69795b64ba46c8e33061a`; clone HEAD — `8b0d698`, поэтому version alignment проверяется явно.
2. Сначала прочитать соответствующие разделы `README.md` и приведённые там примеры; затем публичные API contracts и релевантные upstream examples/tests. Для tool loop точки входа — `README.md` (tool execution/delegates/stopping), `Sources/AnyLanguageModel/ToolExecution.swift`, `Tests/AnyLanguageModelTests/ToolExecutionDelegateTests.swift` и `Tests/AnyLanguageModelTests/StoppedToolCallReplayTests.swift`. Одного поиска по исходникам или собственного failing fixture недостаточно.
3. До реализации записать здесь проверенные version/revision, пути/имена примеров, ожидаемую семантику публичного API и выбранный способ интеграции. В частности, сверить `.stop`, `.provideOutput`, lifecycle/continuation и partial JSON с их штатным назначением; не требовать от одного API поведения другого.
4. При несовпадении сначала пересмотреть предположение или способ использования SDK в приложении. Непокрытый контракт приложения явно вынести на согласование; не менять библиотеку, не объявлять её документированное поведение дефектом и не ослаблять требования автоматически.

`README.md:515–535` и `Sources/AnyLanguageModel/ToolExecution.swift` на этом pin различают `.stop` (остановить, для `String` возможен пустой ответ) и `.provideOutput` (передать внешний результат и продолжить). Для нормального HTTP-раунда нужен второй вариант. Отдельный `respond` после `.stop` проверял другой контракт; ниже под «историей» сохранены результаты того эксперимента.

### 1. Общий HTTP kind и отдельный API type

В существующем `ProviderKind` заменить HTTP-ветви `ollama`, `openAICompatible`, `anthropic` одним `.http`; сохранить реальные non-HTTP виды `serverBacked`, `apple`, `whisper`, `ttsKit`. Добавить `LlmAPIType` с `completions`, `responses`, `anthropic`. Это разные признаки: способ исполнения и wire protocol; превращать все виды провайдеров в HTTP API enum нельзя.

Расширить существующий `ProviderInstance` строковым `apiTypeRaw`, а snapshot — соответствующим API type. Для non-HTTP instances поле пустое и не интерпретируется; для HTTP отсутствие/неизвестное значение даёт ошибку конфигурации, без подстановки completions. Остальные новые stored properties, если понадобятся для целевого контракта, имеют non-optional raw/default представление по правилам SwiftData.

`ProviderInstanceParams.openAICompatibleKind` и `paramsData`, единственная текущая задача которых — брендовый discriminator, после миграции удаляются вместе с пустым params-контрактом и его consumers. API type не помещается в старый brand marker. `metadataJSON` остаётся общей модельной частью, но устаревшие HTTP discovery/brand данные очищаются адресно.

Обновить фабрики, repositories, snapshots и общие switches. Для `.http` connection type остаётся `.http`, conversation authority — локальный runtime, storage kind — `.remote`, как у существующих API-only подключений. Это не превращает HTTP endpoint в `serverBacked` и не меняет single-writer/client-server контракт. Старые raw brands разрешены только в исторической схеме, миграции и её fixtures; существующие пользовательские aliases и непрозрачные Keychain refs переименовывать не нужно.

Альтернатива — сохранять прежние kinds и менять только подписи — оставляет скрытые брендовые ветви и не выполняет задачу.

### 2. Один HTTP runtime вместо старых adapters

`HttpLlmCapability` обслуживает целый HTTP-ход за существующей capability-сессией: принимает подготовленный контекст, выдаёт события и обрабатывает отмену. Ей не нужен внешний контракт `resumeResponseEvents` для HTTP tool calls: промежуточное состояние остаётся в одном `respond`. Выбор модели определяется API type; второй диспетчер или новый фасад не нужен.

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

Каждая страница проходит строгую проверку синтаксиса JSON до декодирования. [До исправления](file:///tmp/valdis-model-page-red.PzwnFl/Listing.xcresult) лишняя запятая на первой странице Completions или на второй странице Anthropic переводила сессию в `connected`. [После исправления](file:///tmp/valdis-model-page-strict.d7whkg/Listing.xcresult) в обоих случаях сессия сообщает `invalidResponse`, частичный список не публикуется, текущий и сохранённый выбор не меняются.

В исследованном SDK готовый model-listing API не установлен. Для этих небольших GET-запросов переиспользовать существующий HTTP transport/URLSession и пригодные части текущего стандартного Anthropic listing; второй SDK ради списка не нужен.

Парсить стандартный ответ выбранного API, включая его pagination, и возвращать исходные model IDs. `display_name`, если это поле протокола, можно использовать как подпись; иначе отображать ID. Порядок/фильтры UI не должны зависеть от `owned_by`, имени сервера или заранее любимой модели. Ошибки HTTP/JSON, в том числе отсутствие `/models`, дают `AppError`; native probe, hardcoded models, автоматическая замена выбора и fallback parsing исключены.

Каждую GET-страницу проверяем на строгий JSON до декодирования моделей. [До исправления](file:///tmp/valdis-model-page-red.PzwnFl/Listing.xcresult) завершающая запятая в первой странице Completions или второй странице Anthropic приводила к `connected`. [После исправления: 39/39 целевых тестов](file:///tmp/valdis-model-page-strict.d7whkg/Listing.xcresult): оба сценария дают `invalidResponse`; частичный список не публикуется, текущий и сохранённый выбор остаются прежними.

Каждая страница проходит строгую проверку синтаксиса JSON до декодирования модели. Тесты реестра с лишней запятой на первой странице Completions и второй странице Anthropic [воспроизводили ложное подключение](file:///tmp/valdis-model-page-red.PzwnFl/Listing.xcresult). [После исправления](file:///tmp/valdis-model-page-strict.d7whkg/Listing.xcresult) оба случая дают `.provider(.invalidResponse)` без публикации частичного списка; текущий и сохранённый выбор модели не меняются.

Отсутствующие image/tool metadata дают существующее tri-state значение `.unknown`, без фиктивного `.supported` или `.unsupported`. Удалить брендовые metadata-запросы и переносить только общую семантику проверок поддержки. Новый cache или reuse-short-circuit не добавлять. Удалённые серверные функции не сохранять за скрытым флагом.

Каждая страница списка проходит строгую проверку JSON перед декодированием моделей. [До исправления](file:///tmp/valdis-model-page-red.PzwnFl/Listing.xcresult) лишняя запятая в первой странице Completions или во второй странице Anthropic приводила к `connected`. [После исправления](file:///tmp/valdis-model-page-strict.d7whkg/Listing.xcresult) в обоих случаях — `failed` с `.provider(.invalidResponse)`, без частичного списка и изменения текущего или сохранённого выбора.

### 4. Два входа, один HTTP-ход

Порядок старта, отмены, публикации, удаления и переподключения определяет [контракт жизненного цикла HTTP-хода](specs/http-llm-generation/spec.md#requirement-http-turn-lifecycle). Ниже — целевое распределение ответственности. Локальный чат и `RealtimeRoutes` входят в `LocalMessageFacet`; WebSocket только доставляет команды и события. Для Apple сохраняется `InferenceRunner.runEvents`.

| Кто отвечает | За какое решение отвечает |
| --- | --- |
| Слой разговора (`LocalMessageFacet`, `LocalConversationsFacet`) | Допуск хода для `conversationID`, чтение истории для `PromptEnvelope`, принятие финала к публикации, запись и доставка `InferenceEvent`, удаление разговора. `ConversationRuntimeStore` даёт доступ к текущей работе, но не принимает отдельного решения о допуске. |
| `CapabilitySessionRegistry` | Выбор подключения и его фаза (`SessionState.phase`), смена провайдера и reconnect. |
| `LlmSession` Valdis | Работа одного подключения, которое может обслуживать несколько разговоров. Отмена и ожидание его задач при `teardown()`. Смена экземпляра не меняет состояние допуска в разговор. |
| `HttpLlmCapability` и SDK | Свежая `LanguageModelSession` из контекста приложения; один публичный non-streaming `respond` на ход, текущий user prompt передан один раз. Сессия SDK сама посылает следующий HTTP-запрос после результатов. Валидный финал, ошибка или отмена закрывают ход; `.toolLoopRequired`, ручной replay и вызов resume для HTTP исключены. |
| Исполнители Valdis | Сохраняются `ToolExecutorClient`, маршрут к инструменту клиента, порядок вызовов, политика пропуска, таймауты и статусы. Делегат передаёт только реальные результаты через `.provideOutput`; `Tool.call` не дублирует исполнение. Восстановимый результат отличается от фатальной ошибки и отмены. |

**Инвариант интеграции:** HTTP-ход строится по документированной модели AnyLanguageModel. Valdis передаёт контекст через `Prompt` и `Transcript`, регистрирует инструменты как `Tool` с `GenerationSchema` и возвращает результаты через `ToolExecutionDelegate`. SDK формирует запросы провайдера и ведёт раунды. Из старого runner переиспользуем только логику, которая нужна для согласованного поведения приложения и совместима с этим контрактом. Само наличие обхода в старом коде не делает его требованием. Переход не меняет Apple recovery. `AsyncStream<InferenceEvent>` остаётся внутренним контрактом приложения, SSE не используется.

`extraBody` передаёт дополнительные generation-параметры с сохранением JSON types и вложенности. Explicit options заменяют соответствующие generation defaults. Конфликт с `stream`, выбранной моделью, подготовленным контекстом или tool definitions отклоняется, а не silently overrides управляющие поля. Thinking/effort задаются явно средствами протокола, без model-name heuristics; reasoning не становится final answer, reasoning-only без calls — явная ошибка. UI произвольных extensions/effort в этом change не добавляется.

### 5. Что доказать до переключения

Основание — статическое чтение pin 1.3.0, не результат запуска. Fixtures используют полные JSON-ответы и записывают исходящие HTTP body, события Valdis и фактические исполнения инструментов.

1. **Исходные аргументы.** `GeneratedContent.swift:179–196` допускает partial JSON; в обоих OpenAI API преобразование происходит до делегата. Начать с `HttpLlmToolArgumentsTests` и проверить существующую границу `HttpLlmTransport`, где доступно тело ответа до SDK. Валидная оболочка с усечённой строкой `arguments` должна дать `AppError`, ноль исполнений и ноль запросов продолжения. Проверять уже нормализованный объект недостаточно. Полный второй декодер протокола потребует отдельного решения.
2. **Текст и replay.** `Models/OpenAILanguageModel.swift` и `Models/AnthropicLanguageModel.swift` при успешных раундах складывают промежуточный текст с финальным. Valdis берёт полный текст из `final.content`; извлекать его из HTTP body или публиковать до инструментов не требуется. Для трёх API проверить порядок вызовов, реальные результаты и полный финал без повтора текста. Во втором HTTP body проверить IDs и outputs, reasoning items Responses и signed thinking Anthropic; после двух раундов — одно сохранённое сообщение. См. upstream `ResponsesAssistantHistoryTests.swift`, `AnthropicReasoningTests.swift`.
3. **Остановка.** В `ProfileToolExecution.swift:224–251,311–312` решения для calls запрашиваются по порядку, `.provideOutput` привязывается к ID. `toolCallDecision` не бросает ошибку. Доказать, что восстановимый результат действительно доходит до модели, а фатальная ошибка, отсутствующий результат и отмена во время ожидания клиента прекращают ход до следующего вызова/запроса. Не подменять ошибку успешным пустым ответом.
4. **Жизненный цикл.** Граница покрытия [контракта](specs/http-llm-generation/spec.md#requirement-http-turn-lifecycle) по существующим fixtures:

   | Сценарий | Подтверждённое поведение | Результат проверки спорного порядка событий |
   | --- | --- | --- |
   | Stop / замена | [Локальный тест](../../../ValdisTests/v2/Conversations/LocalMessageFacetTests+Http.swift) останавливает A при подготовке каталога; [WebSocket-тесты](../../../ValdisTests/RealtimeRoutesHttpTurnTests.swift) проверяют отмену ожидания инструмента и поздний результат A после старта B. | **Исправлено.** Если Stop обработан до получения сессии, её поздняя выдача не запускает POST и не сохраняет ответ. Новый запрос после Stop проходит независимо. Ошибка получения сессии для остановленного хода не переводит разговор в `error`. |
   | Замена до получения сессии | `testLateSessionForOlderTurnCannotReplaceRunningNewerTurn` выдаёт сессию A, когда B уже ждёт результат клиентского инструмента. | [До исправления](file:///tmp/valdis-review-lanes.iaMS1S/AdmissionRed.xcresult) A отменял B и отправлял лишний POST. [После исправления](file:///tmp/valdis-review-lanes.iaMS1S/AdmissionGreen.xcresult) A не отправляет запрос, B получает результат и сохраняет единственный ответ. |
   | Публикация / история | `testReplacementWaitsForPendingTerminalPublicationBeforeStreaming` задерживает событие **после** записи A и проверяет порядок `idle` → `streaming`. | **Исправлено.** `LocalMessageFacet` читает историю при подготовке запроса; для HTTP эта подготовка начинается после завершения принятой публикации A. В `testNextHttpPromptReadsHistoryAfterPredecessorSaves` B приходит до записи A, а его POST содержит финал A ровно один раз в роли `assistant`. |
   | Удаление | `testDeletionDrainsPublicationAndDiscardsQueuedReplacement`: B уже ждёт, когда начинается удаление; после него нет сообщений и второго POST. | **Исправлено.** `LocalMessageFacet` закрывает приём для `conversationID` до первого ожидания и до конца удаления. `testTurnArrivingDuringDeletionIsRejectedOverWebSocket`: B получает `inference.conversation_being_deleted` по своему `request_id`, POST только у A, история пуста. Ход, ожидающий подключения до удаления, отзывается, не задерживая удаление. При ошибке удаления новый пользовательский ввод снова принимается. |
   | Правка вопроса во время публикации | `testEditDuringFinalPublicationExcludesOldAnswerFromNextPrompt` задерживает уже принятый финал A перед записью и отправляет правку исходного вопроса. | **Исправлено.** Правка дожидается принятой публикации в этом разговоре. Сохранённый ответ помечается удалённым для синхронизации; в видимой истории и в следующем POST есть исправленный вопрос, старого ответа нет. |
   | Смена подключения / reconnect | `testProviderSwitchDrainsClientToolBeforeNewSessionUsesConversation` проверяет смену провайдера с ожидающим инструментом; [тест реестра](../../../ValdisTests/v2/CapabilitySessionRegistryTests+LlmLifecycle.swift) проверяет последнюю редакцию настроек во время завершения старой сессии. | Реестр сохраняет запрос на reconnect для выбранного провайдера до обработки текущего перехода: при `failed` создаётся новая сессия (2 вызова фабрики с учётом первого подключения); при `connected` сохраняется прежняя (1 вызов). Если выбор снят во время `shutdown()` при reconnect, реестр завершает переход в `.idle` без провайдера и без нового подключения. |

   [До исправления: 10 тестов × 3 повтора](file:///tmp/valdis-http-races-repeat.GdGIrM/Races.xcresult) воспроизвели три дефекта. После исправления удаления: [50/50 целевых тестов на macOS](file:///tmp/valdis-delete-admission.ScKGCk/Delete.xcresult), [четыре сценария удаления × 3 повтора](file:///tmp/valdis-delete-repeat.WAfJLY/Repeat.xcresult). После исправления истории: [51/51 целевых тестов на macOS](file:///tmp/valdis-history-publication.tZonF1/History.xcresult), [два сценария публикации × 3 повтора](file:///tmp/valdis-history-repeat.p2xTeD/Repeat.xcresult). После исправления reconnect: [52/52 теста реестра](file:///tmp/valdis-reconnect.PsvQug/Registry.xcresult). В [повторном прогоне](file:///tmp/valdis-stop-edit.NY6kkn/Races.xcresult) оба сценария reconnect прошли по три раза; оба новых теста (Stop до получения сессии и правка до записи финала) воспроизвели свои дефекты во всех трёх повторах. После исправления Stop: [49/49 целевых тестов](file:///tmp/valdis-stop-admission.Adn4lI/Stop.xcresult), [три сценария Stop × 3 повтора](file:///tmp/valdis-stop-repeat.9oaCXP/Repeat.xcresult). В тот прогон не входил ещё красный тест правки до записи финала. После исправления правки: [50/50 целевых тестов](file:///tmp/valdis-edit-publication.YkStZH/Edit.xcresult), [правка, замена и удаление во время публикации × 3](file:///tmp/valdis-edit-repeat.4DNDMu/Repeat.xcresult). Прогоны на fixtures и in-memory storage не заменяют приёмку 2.6.

   [Совместная проверка трёх исправлений: 136/136 на macOS](file:///tmp/valdis-review-integrated.RNEPlT/Combined.xcresult). Вместе проверены замена хода до получения сессии, снятие выбора во время reconnect и усечение Completions: `finish_reason: "length"` с `tool_calls` даёт ошибку до первого исполнения, а ответ только с текстом сохраняет прежнее поведение.

**Исследование границы для 1.2.** В README 1.3.0, раздел «HTTP Transport», описаны собственный transport и передача готового body в handler. `Shared/Transport.swift:25–33,56–85`: `HTTPResponseBody` одноразовый, доступны `collect()` и публичный `init` из последовательности `Data`. `Shared/HTTPTransport+Fetch.swift:85–95`: SDK собирает body внутри handler, а декодирует после `send`. Значит, `HttpLlmTransport` может проверить весь раунд до вызова handler, при отказе бросить `AppError`, при успехе передать новое одноразовое body **из тех же байтов**, не сериализуя JSON заново.

На двух исходных `toolCallsResponse` из `AnyLanguageModelFixtures.swift` и двух копиях с удалённой `}` только во вторых `arguments` выполнена проверка данных вне приложения: все четыре внешних body валидны; разбор внутренних строк обнаружил ошибку только во вторых вызовах изменённых копий. Полная модель ответа не нужна, но проверка знает форму вызовов. По `Models/OpenAILanguageModel.swift:596–624,2270–2358` это `choices[0].message.tool_calls[].function.arguments` для Completions, `output[].function_call` (элемент с `type == function_call`) и вложенные `message.content[]` с `type == tool_call/tool_use` для Responses. В Responses аргументы встречаются также готовым объектом, а у вложенных вызовов поле `input` может заменять `arguments`; произвольный поиск ключа по всему JSON неверен. Цена — дополнительный разбор полного HTTP body на проверяемом пути. Прогон подтверждает различимость исходных данных, но не выполнение Swift-кода, `AppError`, счётчики исполнения или побайтовую передачу в SDK: это проверяет fixture на стыке транспортов.

**Anthropic: усечённый вызов инструмента.** При `stop_reason: "max_tokens"` и блоке `tool_use` валидатор отклоняет весь раунд до SDK: `AppError`, ноль исполнений, только первоначальный POST. В контрольном ответе меняется лишь `stop_reason` на `"tool_use"`: тот же разрешённый схемой `input: {}` исполняется один раз, затем SDK отправляет результат и получает финал. [Воспроизведение до исправления](file:///tmp/valdis-anthropic-stop.3Mf2aE/StopReason.xcresult) · [После исправления: 33/33 на SDK 1.3.0](file:///tmp/valdis-anthropic-guard.Q2wMFd/Guard.xcresult). Правило относится только к ответам с `tool_use`.

**Повтор ID вызова в одном раунде.** До исправления [все три API исполняли оба вызова](file:///tmp/valdis-duplicate-call-id.27cRVR/CallIDs.xcresult). Теперь валидатор проверяет идентификаторы в пределах одного ответа до SDK: `tool_calls[].id` (Completions), `function_call.call_id` (Responses), `tool_use.id` (Anthropic). В Responses верхнеуровневые и вложенные вызовы проверяются вместе. [37/37 целевых тестов](file:///tmp/valdis-call-id-guard.zEBS0W/CallIDs.xcresult): при повторе — ошибка, ноль исполнений и только исходный POST; с разными ID штатные раунды завершаются.

**Приёмка 1.2 (macOS, Xcode).** `HttpLlmToolArgumentsTests`: 4 passed / 0 failed / 0 skipped, `/tmp/valdis-tool-arguments-1.2.jvFBJa/Arguments.xcresult`. Проверен чистый checkout `194d948d2dac46d19db69795b64ba46c8e33061a`. SDK-сессия со штатным исполнением инструментов, без `.stop`, получает `.inference(.toolExecutionInvalidInput)` до обоих вызовов: счётчик исполнений 0, отправлен только первоначальный запрос. Проверены усечённые вторые вызовы обоих OpenAI API и вложенный Responses `input` с лишней запятой. Контрольные ответы с исходными пробелами доходят до `HTTPTransport` handler побайтово. Оболочку читает `JSONDecoder`; для строк аргументов используется системный JSON-парсер JavaScriptCore без исполнения скриптов, поскольку Foundation принимает завершающую запятую. Остальные требования к SDK-ходу и производительность не проверялись.

**Проверка 1.3 — порядок вызовов, replay и финал.** В [предыдущем прогоне трёх API](file:///tmp/valdis-sdk-turn-1.3.1UDBer/Turn.xcresult) на чистом pin `194d948d2dac46d19db69795b64ba46c8e33061a` (Xcode 27.2, macOS arm64) единственный отказ в каждом тесте относился к снятому требованию: до первого инструмента в публичном transcript не было текста. `final.content` содержал полный ответ `Checking both cities.Paris is warmer.`.

На каждом API один `session.respond` сделал три non-streaming запроса: два вызова инструментов → результаты `.provideOutput` → третий вызов → результат → финал. Подтверждены порядок, IDs, выходы по фактическим аргументам fixture, отсутствие второго исполнения через `Tool.call` и лишнего user prompt. Responses вернул исходный reasoning item с encrypted content, Anthropic — исходный блок thinking с подписью; в продолжениях есть начальный текст. README pin (§ Tool Execution), `Tests/AnyLanguageModelTests/{ToolExecutionDelegateTests,ResponsesAssistantHistoryTests,AnthropicReasoningTests}.swift` подтверждают назначение delegate/replay, но не обещают ранний текст. В `ProfileToolExecution.swift:224–239` delegate получает calls; `Models/OpenAILanguageModel.swift:613–668,773–827` и `Models/AnthropicLanguageModel.swift:553–620` сохраняют текст для replay и итоговой строки. [Исторический эксперимент Completions](file:///tmp/valdis-completions-early.afcXMJ/Probe.xcresult) подтвердил, что `.completed` с полным `final.content` даёт одно сообщение в истории и одно событие создания. **Приёмка 1.3:** [прогон четырёх обновлённых тестов](file:///tmp/valdis-alm-turn.hnmS1j/Turn.xcresult) на macOS arm64 с чистым checkout 1.3.0: 4 passed / 0 failed / 0 skipped. Проверены три API и одна сохранённая и опубликованная реплика Completions без наблюдателя HTTP body.

**Приёмка 1.4 — остановка хода (4/4).** `AnyLanguageModelToolStopTests` изолирует общий delegate на Completions. По исходнику pin `ProfileToolExecution.swift:224–251`, `.stop` прекращает обход до следующего решения; SDK при этом может вернуть обычный строковый response. В fixture делегат сохраняет причину остановки на один ход. Обёртка проверяет отмену и причину перед выдачей финала. Сравниваются восстановимый результат и фатальная ошибка с одинаковым кодом таймаута: продолжение зависит от `ToolExecutionOutcome`, а не кода ошибки. Для отсутствующего output и отмены в ожидании результата используется настоящий `ClientToolExecutionBroker` без сети. Тесты проверяют границу возврата финала, не UI или публикацию `InferenceEvent` рабочей capability. При фатальном таймауте, пустом результате клиента и отмене обработан только `call_1`, отправлен только исходный HTTP-запрос, успешный финал не возвращён. После отмены клиент получил abort, у брокера не осталось ожидающих запросов этого ответа.

**Приёмка 1.5.** [Сводный прогон Xcode на macOS arm64](file:///tmp/valdis-alm-stage1.7bFaXt/Stage1.xcresult): `HttpLlmToolArgumentsTests`, `AnyLanguageModelContractTests`, `AnyLanguageModelToolStopTests` — 12 passed / 0 failed / 0 skipped. Checkout AnyLanguageModel чистый, revision `194d948d2dac46d19db69795b64ba46c8e33061a`. Группа 1 завершена; интеграцию рабочей HTTP capability этот прогон не проверяет.

Если обязательный контракт недостижим на публичной границе неизменённой 1.3.0, сохранить минимальный пример и согласовать решение **до переключения фабрики, схемы и удаления адаптеров**. Тихое ослабление порядка событий или валидации, патчи, private metadata, streaming и runtime fallback исключены.

**Приёмка 2.2 — полный HTTP-ход без переключения фабрики.** `HttpLlmCapability.respond` создаёт новую SDK-сессию из истории и передаёт текущий `Prompt` в `session.respond` один раз. `HttpLlmToolDelegate` передаёт приложению исходный ID, имя и аргументы предложенного инструмента. Успешный или восстановимый результат возвращается через `.provideOutput`; при фатальной ошибке или отмене делегат останавливает обход, а capability не принимает остановленный ответ за финал. Для Responses запрашивается `reasoning.encrypted_content` с `store: false`. `HttpLlmTransport` проверяет каждый POST-ответ до SDK: текст из предыдущего раунда не может скрыть пустой или reasoning-only финал. Валидация не собирает историю и не строит запросы продолжения.

[Сводный прогон 2.2](file:///tmp/valdis-alm-22-final.nd2GfP/Step22.xcresult): 25 passed / 0 failed / 0 skipped на macOS arm64, AnyLanguageModel 1.3.0. Покрыты три API с двумя раундами, исходные ID и аргументы, запрет незаявленного инструмента, ошибочный финал после успешного раунда, credential/HTTP ошибки, пути, headers, timeout, extensions и SSE. Тесты остановки теперь идут через саму capability, включая отмену ожидания в `ClientToolExecutionBroker`. Реальные endpoints, рабочая фабрика и вход через фасет в эту проверку не входят.

**Проверка 2.3 — штатные схемы инструментов.** На том же чистом pin 1.3.0 использован путь из `README.md` (§ Tool Calling): `Tool.parameters: GenerationSchema` → `LanguageModelSession(model:tools:transcript:)`. В `HttpLlmCapability` нет подстановки `tools` через `extraBody`. [Xcode: 27/27, включая два теста исходящих схем](file:///tmp/valdis-alm-23-schema.TBAsPc/Schema.xcresult). В фактических POST для Completions, Responses и Anthropic схема `NearbyPlacesTool.inputSchema` сохранила обязательный `query`, типы необязательных полей и запрет лишних свойств. Контрпример для динамического каталога: `{ "type": "object", "properties": {}, "additionalProperties": true }` в каждом из трёх запросов получил `additionalProperties: false`. Это меняет множество допустимых аргументов: до преобразования `{ "custom": 1 }` разрешён, после — нет. `GenerationSchema.swift` при декодировании объекта хранит properties/required, а при кодировании по умолчанию пишет `additionalProperties: false`. Это синтетический пример допустимой MCP-схемы, не наблюдение за живым сервером. Проверка характеризует SDK, но не разрешает сужать схемы каталога. Для открытых MCP-схем пока оставляем штатное поведение SDK: отдельную проверку перед запросом и обход не добавляем. Этот случай не блокирует 2.3; вернёмся к нему, если ограничение проявится на реальном инструменте.

**Проверка 2.3 — контекст на границе SDK.** По `README.md` 1.3.0 (§ Image Inputs) используем `respond(to:images:options:)`: текущий текст и изображения передаются отдельно от `Transcript` предыдущих сообщений. `Transcript.ImageSegment(data:mimeType:)` передаёт байты, а не локальный URL. На двух ходах одной capability для каждого API проверены изменённая история, отсутствие ответа предыдущей SDK-сессии, единственное вхождение текущего текста и обеих картинок у своих сообщений. [Xcode: 28/28, шесть исходящих запросов во вложениях](file:///tmp/valdis-alm-23-context.ZDPAJE/Context.xcresult). Тест получает готовый envelope с маркером summary; сам proactive summary и маршрут фасета здесь не проверяются.

Для одинаковой `Transcript.Entry.instructions` Completions отправил `role: system`, Responses — верхнеуровневое `instructions`, а Anthropic — первое сообщение `role: user` без верхнеуровневого `system` ([запрос](file:///tmp/valdis-alm-23-context.ZDPAJE/requests/39E4D9E6-72C6-462A-9CE6-CDB4BDEAF55A.json)). На pin `194d948d2dac46d19db69795b64ba46c8e33061a` в `Sources/AnyLanguageModel/Models/AnthropicLanguageModel.swift:529` non-streaming путь передаёт `system: nil`, а на строках 1161–1167 явно кодирует инструкции как пользовательское сообщение. Действующий `AnthropicLlmCapability.buildComponents(envelope:)` передаёт их в `system`. Текст сохраняется, роль отличается; влияние на поведение модели на живом endpoint не проверялось. Открыт [upstream issue #431](https://github.com/huggingface/AnyLanguageModel/issues/431). Подстановка `system` в HTTP body не применялась; приёмка системной роли Anthropic остаётся открытой.

**Проверка 2.3 — локальный фасет и активная сессия.** Для нового `ProviderKind.http` фасет передаёт ход захваченной `LlmSession`; Apple и действующие брендовые подключения остаются на прежнем маршруте. В `LocalMessageFacetTests.testHttpSessionUsesSummaryImagesAndToolResultsThenRereadsEditedHistory` с in-memory хранилищем SDK Completions получил сохранённое резюме и две картинки у своих сообщений. Два вызова инструмента получили разные результаты по аргументам; SDK отправил один запрос продолжения, а в истории появилась одна финальная реплика. После редактирования первого сообщения следующий запрос не содержал прежнего резюме, ответа или вызовов. `InferenceRunner` не вызывался. [9 затронутых наборов Xcode: 109 passed, 0 failed, 0 skipped](file:///tmp/valdis-alm-23-final.Bdhn08/Facet.xcresult). Фабрика не переключена. Сквозной WebSocket-вход и задержанный результат A при замене на B относятся к 2.4.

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

- **SDK нормализует аргументы** → проверять их до преобразования (раздел 5); исторические `.stop` fixtures не являются приёмкой.
- **Стандартный API не даёт native model list/metadata/unload** → осознанно убрать эти функции, показывать `.unknown`/явную ошибку; не возвращать branded probes под другим именем.
- **Смена schema повредит старый store или выбранную модель** → frozen legacy shapes, persistent V5→V6 fixtures, сохранение IDs/Keychain refs, повторное открытие и отсутствие reset fallback.
- **Неподдерживаемый endpoint либо прежний model ID после миграции** → сохранить настройки и показать `AppError`; не обещать совместимость любого сервера и не добавлять специальные Ollama fixes.
- **Общие consumers заденут non-HTTP providers** → ограничить их изменения HTTP kind, проверить Apple/client-server/STT/TTS selections и loopback invariant.

## Migration Plan

1. SDK уже закреплён. После команды на реализацию проверить новую границу на записанных HTTP-ответах без подключения рабочей фабрики; запуски Xcode только по отдельной просьбе. Без успешных проверок группы 1 к переносу не переходить.
2. После gate реализовать целевые domain/runtime/listing, миграцию и UI проверяемыми инкрементами. Перед каждым широким этапом зафиксировать затрагиваемые подпункты; не запускать пользовательскую миграцию как побочный эффект разработки.
3. Проверить миграцию на отдельном fixture-store с существующими подключениями/выборами и secret adapter. Запуск приложения на пользовательском store — отдельное разрешённое действие, с заранее согласованной резервной копией; текущий planning ничего не мигрирует.
4. Переключить фабрику и удалить старые adapters/SDK/brand rules после соответствующих проверок. Старый путь допустим только как временно ещё не заменённый код этапа, без runtime fallback; в конечном результате его нет.
5. Итоговая сборка и tests — через Xcode после отдельной просьбы для этого шага; коммит — только по явной команде. Автоматического downgrade store нет; возврат старой версии после миграции требует восстановления согласованной backup и отдельного решения. Архивирование и публикация не разрешены текущей командой.

## История экспериментов до смены архитектуры

Далее сохранены прежние номера задач, команды и результаты. Это журнал эксперимента с внешним продолжением, а не указания к новому checklist или разрешения на запуск.

### Прежний этап 2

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

### Прежний этап 1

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

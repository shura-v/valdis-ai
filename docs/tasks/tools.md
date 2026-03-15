# Tools UI-first

Статус: активная задача.

## Контекст

- `Tools` это отдельная вкладка в `Settings`.
- Пользователь управляет локальными tools текущего runtime.
- Есть глобальный чекбокс `Use tools`; если он выключен, весь tools runtime считается отключённым.
- При подключении к серверу есть только общий чекбокс `Use server tools`.
- MCP servers редактируются как валидный JSON-конфиг для MCP servers и не используются при включенном `Use server tools`.
- Перед реализацией tool loop сначала нужно зафиксировать UI, persisted settings и session-level propagation client tools.

## Цель

- Сначала реализовать `Settings > Tools` как source of truth для tool policy.
- После handshake отправлять на сервер session-level snapshot client tools.
- В runtime execution path собирать итоговый `ToolCatalog` из client tools, local tools текущего runtime и позже MCP tools по простой merge policy.
- Не начинать с полной tool-loop архитектуры, пока не зафиксирован пользовательский flow.

## Основные решения

- `Tools` это отдельная вкладка в `Settings`, а не вторичный экран внутри provider setup.
- Глобальный `Use tools` включает/выключает весь tools runtime целиком и является верхнеуровневым gate для local, server и позже MCP tools.
- Фаза 1 поддерживает multi-select для локальных client tools, но первая реально реализованная tool в этом наборе — `nearby_places`.
- Клиент не знает и не показывает список server-local tools.
- `Use server tools` только разрешает серверу добавлять свои local tools в inference catalog.
- При конфликте имени tool приоритет у client tool.
- MCP settings уже редактируются и валидируются в phase 1, но сам MCP JSON пока не участвует в runtime execution.
- MCP settings сохраняются независимо, но не используются, если включен `Use server tools`.
- Session-level tool catalog клиента отправляется отдельным event после успешного handshake, а не через `conversation.response.create`.
- Для `nearby_places` первый follow-up инкремент после UI surface — системный permission request при включении toggle; runtime execution и tool loop остаются отдельным следующим шагом.
- Для permission-gated tools persisted toggle выражает user intent и не откатывается автоматически при denial; effective availability пересчитывается отдельно и должна быть видна в diagnostics/health check.

## Инкременты phase 1

- Инкремент 1: `Settings > Tools` surface.
- Инкремент 2: persistence и MCP JSON validation.
- Инкремент 3: session-level propagation client tools.
- Инкремент 4: runtime merge policy и wiring.
- Execution boundary фиксируем в рамках phase 1 и не размываем между инкрементами.

### Инкремент 1. Settings surface

- [x] Добавить вкладку `Settings > Tools`.
- [x] Сделать обычную форму с секциями по аналогии с другими вкладками `Settings`.
- [x] Добавить глобальный чекбокс `Use tools`.
- [x] Если `Use tools` выключен, скрывать остальные tools settings (`local tools`, `Use server tools`, `MCP servers`).
- [x] В фазе 1 секция local tools поддерживает multi-select для локальных client tools.
- [x] Первая реально доступная local tool в phase 1 — `nearby_places`.
- [x] Под каждым local tool показывать краткий explanatory text.
- [x] Для tools, зависящих от системных permissions, под toggle показывать пояснение, что доступ нужно отдельно подтвердить в permission prompt системы.
- [x] Для `nearby_places` phase 1 фиксирует UI-точку входа для отдельного follow-up: при включении toggle дальше должен запрашиваться системный location permission prompt, без расширения этого инкремента на live runtime execution.
- [x] Для permission-gated local tools UI не должен silently rollback toggle после denial; warning state и дальнейший health reporting решаются отдельным follow-up поверх сохранённого user intent.
- [x] Добавить чекбокс `Use server tools`.
- [x] Если активен server provider, чекбокс доступен; иначе остаётся видимым, но disabled.
- [x] Добавить секцию `MCP servers` с валидным JSON-конфигом для MCP servers.
- [x] В фазе 1 секция `MCP servers` уже содержит multiline JSON editor, а не только placeholder под будущий runtime.
- [x] MCP JSON editor валидирует JSON-формат и не даёт сохранить некорректный конфиг.
- [x] Если включен `Use server tools`, секция `MCP servers` остаётся видимой, но disabled, с явным пояснением, и не участвует в runtime policy.
- [x] Если `Use server tools` выключен, сохранённые MCP settings снова показываются и продолжают действовать.

### Инкремент 2. Persisted app settings

- [x] Не вводить новую SwiftData-модель для tools settings.
- [x] Хранить tools settings в существующем `AppSettingsFeature` через `DefaultsService`.
- [x] В app settings хранить:
  - `useTools` как `Bool`,
  - `enabledLocalTools` как список stable ids (`[String]`) для локальных client tools,
  - `useServerTools` как `Bool`,
  - raw MCP JSON как `String`.
- [x] Persisted `useServerTools` остаётся source of truth: если toggle временно недоступен вне server provider, это не перетирает сохранённое значение, и при возврате к server provider UI восстанавливает его из settings.
- [x] Для client tool различать:
  - `id` как stable local identity для persistence и внутреннего сопоставления,
  - `name` как protocol/runtime tool name, уникальный в `ToolCatalog`,
  - `displayName` как UI label.
- [x] Не хранить в settings список server-local tools.
- [x] Не проектировать здесь общий registry/tool loop API заранее.

### Инкремент 3. Client tools session propagation

- [x] Persisted tools settings остаются app-level source of truth, но runtime snapshot client tools существует только per active connection.
- [x] После успешного realtime handshake клиент должен отправлять `client.tools.updated`.
- [x] `client.tools.updated` содержит `toolsEnabled` и полный effective snapshot client tools для текущей session; при `toolsEnabled = false` snapshot отправляется пустым.
- [x] Effective snapshot client tools для текущей session содержит как минимум `id`, `name`, `displayName`, `description`, `inputSchema` и `enabled`.
- [x] При изменении tools settings клиент повторно отправляет полный snapshot.
- [x] Для известных клиенту overlapping tools snapshot должен различать `enabled` и `disabled`, а не только присутствие/отсутствие tool в списке.
- [x] До получения `client.tools.updated` сервер считает, что client tools отсутствуют.
- [x] При disconnect snapshot client tools очищается.

### Инкремент 4. Runtime merge policy

- [x] Сервер хранит текущий snapshot client tools рядом с realtime session state, только для текущего active connection.
- [x] В execution path runtime `ToolCatalog` уже собирается по простой policy:
  - [x] сначала проверяется глобальный `useTools` / `toolsEnabled`,
  - [x] сначала `remoteClient`,
  - [x] затем `local` текущего runtime, если этот источник разрешён текущим request context,
  - [x] затем `mcp`, если этот режим позже активен.
- [x] При одинаковом runtime name tool приоритет у `remoteClient` уже действует в runtime execution path.
- [x] Если клиент явно знает tool по runtime `name`, но пометил её как `disabled`, server-local tool с тем же `name` не должен подмешиваться в runtime execution path.
- [x] Stable `id` используется для persistence и локального сопоставления client tools; merge и conflict resolution выполняются по runtime `name`; `displayName` используется только в UI.
- [x] Клиент не получает обратный список server-local tools.

#### Подинкременты для Инкремента 4

##### 4.1 Session-layer client snapshot

- [x] Realtime session state хранит только client snapshot и не требует от клиента знания local/MCP tools текущего runtime.
- [x] Merge policy не привязана к websocket/server helper и может одинаково применяться в local и realtime execution paths.

##### 4.2 Runtime wiring: request assembly

- [x] `RealtimeRoutes` передаёт дальше только client tools snapshot и `useServerTools` для текущего active connection, без runtime merge.
- [x] `LocalMessageFacet` остаётся entry point и сам собирает runtime `ToolCatalog` для execution path из client snapshot, local tools и позже MCP tools.

##### 4.3 Current closure

- [x] Инкремент 4 заканчивается на runtime tool catalog propagation до execution path (`LlmInferenceRequest.tools`) без включения provider-specific tool execution.
- [x] Provider-facing tool execution для `OpenAICompatible`, `Anthropic`, `Ollama` и `AppleFoundationModels` вынесен в follow-up phase.

### Phase 1 guardrails. Execution boundary

- [x] `LocalMessageFacet` остаётся entry point для response execution.
- [x] `LocalMessageFacet` отвечает за conversation response lifecycle и подготовку runtime inference request: history, state transitions, request/response ids, error application, effective tool catalog resolution и reset stateful session при изменении effective tool set.
- [x] Session-level tools settings и `client.tools.updated` не должны идти через `LocalMessageFacet`.
- [x] Хранение client tool snapshot должно жить рядом с websocket/session state.
- [x] Merge policy живёт в execution path, а не только в realtime/server layer; realtime лишь поставляет client tool state, когда он доступен.
- [x] `client.tools.updated` остаётся session-level state, а не conversation-level command.

### Follow-up phase. Execution event architecture plan

#### 5.1 Introduce execution event model

- [x] Ввести `InferenceEvent` / более rich `LlmInferenceResult` как execution stream model рядом с текущим terminal `LlmResponseResult`.
- [x] На первом шаге покрыть только уже существующие terminal состояния: `completed`, `failed`, `cancelled`, без tool loop и без text streaming.
- [x] `InferenceRunner` должен уметь выдавать `AsyncStream<InferenceEvent>` без знания про UI, transport и side-effect consumers.

#### 5.2 Bridge to current response lifecycle

- [x] Добавить adapter/collector, который собирает `AsyncStream<InferenceEvent>` обратно в текущий `LlmResponseResult`, чтобы не ломать существующие call-sites одним большим diff.
- [x] Текущие stateless/stateful/summary/overflow paths должны продолжать работать через этот adapter без изменения бизнес-поведения.

#### 5.3 Move orchestration to event consumption

- [x] `LocalMessageFacet` должен остаться orchestration layer: слушать execution stream и применять текущий conversation response lifecycle поверх событий.
- [x] Не раздувать `LocalMessageFacet` большим `switch` по всем event types; нужен `InferenceEventHandler` layer или набор специализированных handlers.
- [x] Side effects должны жить вне `InferenceRunner`: conversation/history application, tool execution, streaming UI state и realtime emission должны обрабатываться отдельными consumers/dependencies.

#### 5.4 Prepare tool and streaming integration

- [x] Tool loop и streaming нужно строить поверх этого execution stream, а не через отдельные параллельные event models.
- [x] Когда появятся tool events, они должны быть response-scoped и проходить через тот же execution stream / общий event pipeline.
- [x] Пользовательский индикатор `tool is being called` должен строиться как ephemeral response-scoped UI state, а не как `ConversationItem` и не как persisted history.

#### 5.5 Tool loop preparation

- [x] Зафиксировать единый contract между provider step и runtime tool loop: normalized provider result, `toolCall` path, append-back semantics и правило, что tool-enabled provider path не считается включённым без полного loop.
- [x] Зафиксировать provider-specific integration points для `OpenAICompatible`, `Anthropic`, `Ollama` и `AppleFoundationModels`, включая анти-регрессионное правило: tool-enabled запрос не должен деградировать в `Assistant returned empty content`, если модель вернула tool call вместо обычного текста.

Tool loop contract:

- `provider step` возвращает только normalized execution events: `textDelta`, `toolCall`, terminal `completed` / `failed` / `cancelled`.
- `toolCall` является non-terminal response-scoped событием: оно не завершает response lifecycle и не должно конвертироваться в assistant message или `Assistant returned empty content`.
- После `toolCall` runtime обязан выполнить tool executor и добавить результат обратно в provider conversation в provider-native формате, прежде чем запускать следующий model step.
- `append-back` означает именно возврат результата tool execution в тот же provider conversation context, а не локальное сохранение отдельно от model loop.
- Terminal completion наступает только когда provider возвращает финальный assistant result без необходимости следующего tool step.
- Tool definitions в provider request считаются безопасно включёнными только вместе с inbound tool-call handling, tool executor contract и provider-specific append-back loop.

Provider-specific integration points:

- `OpenAICompatible`
  inbound tool-call parsing: `tool_calls` / `finish_reason == "tool_calls"`; append-back: `tool` message с `tool_call_id` и serialized result.
- `Anthropic`
  inbound tool-call parsing: `tool_use` content blocks; append-back: `tool_result` block в следующем message payload.
- `Ollama`
  inbound tool-call parsing: `tool_calls`; append-back: tool result message в Ollama chat payload format.
- `AppleFoundationModels`
  inbound tool-call parsing: transcript/tool output path; append-back: transcript tool output в stateful conversation context.
- Анти-регрессионное правило для всех provider paths:
  если модель вернула tool call вместо обычного текста, execution path должен перейти в `toolCall` loop, а не падать в `Assistant returned empty content`.

Server-backed end-to-end contract:

- Для `server-backed` client tools source of truth остаётся клиент, а не host runtime.
- `client.tools.updated` описывает только tool definitions и availability со стороны клиента; этого недостаточно для реального execution.
- Изменение набора tools влияет только на будущие tool calls.
  Уже запущенный execution не revoke-ится из-за нового `client.tools.updated`; явная остановка происходит только через cancel inference / delete conversation / disconnect и другие terminal lifecycle причины.
- Настоящий end-to-end flow для `server-backed` client tool должен быть таким:
  `provider.step(on host) -> toolCall -> host emits execute request to client -> client executes tool locally -> client returns tool result -> host append-back -> provider continuation -> terminal completion`.
- Remote execution/result round-trip для `server-backed` client tools реализован через `tool.execute.request` / `tool.execute.result` / `tool.execute.cancel`.
- Готовность конкретной client-advertised tool для `server-backed` execution определяется отдельно через rollout policy и readiness её live executor/contract.
- Host-local execution допустим только для host-local/server-local tools; его нельзя silently приравнивать к client-side execution.

#### 5.6 Tool loop runtime and provider enablement

- [x] Ввести единый normalized result для provider step: `textDelta`, `toolCall`, terminal `completed` / `failed` / `cancelled`.
- [x] Для каждого провайдера добавить parser входящего tool-call ответа:
  `OpenAICompatible`: `tool_calls`; `Anthropic`: `tool_use`; `Ollama`: `tool_calls`; `AppleFoundationModels`: transcript/tool output path.
- [x] Добавить единый tool executor contract: `tool name + JSON args -> ToolExecutionResult | AppError`.
- [x] Добавить provider-specific append-back payload builders для результата tool execution:
  `OpenAICompatible`: `tool` message; `Anthropic`: `tool_result`; `Ollama`: tool result message; `AppleFoundationModels`: transcript tool output.
- [x] Собрать orchestration loop в runtime:
  `provider.step(...) -> toolCall event -> execute tool -> append result -> repeat`, а terminal text/result завершает текущий response lifecycle.
- [x] Для `server-backed` реализован отдельный end-to-end path для client tools:
  host orchestration + client-side execution + tool result round-trip + provider continuation.
- [x] После перевода всех локальных inference call-sites на event path удалить terminal-only bridge API и adapters: `createResponse()` / `sendTurn()` на capability/session слое, `LlmResponseResultCollector` и другие helper-ы, которые существуют только для сворачивания `AsyncStream<InferenceEvent>` обратно в `LlmResponseResult`.
  Cleanup boundary:
  это можно делать только после миграции оставшихся production consumers off `LlmResponseResult` (`InferenceSessionsClient`, `ServerBackedMessageFacet`, `ConversationTitleGenerator`, summary/overflow helpers). Частичный выпил terminal bridge снизу без этой миграции создаст полуживой контракт и дублирующие adaptation paths.
- [x] Для `OpenAICompatible` отдельно проверить поведение провайдеров/endpoint'ов с `supportSnapshot.tools == .unknown`; rollout решения фиксировать по результатам ручной провайдерной проверки, а не предполагать заранее единое правило для всех.
- [x] Только после этого включать tool definitions в provider requests для конкретного провайдера.

#### 5.7 Server-backed client tool round-trip and top-level event migration

- [x] Перевести оставшиеся top-level production consumers с `LlmResponseResult` на event-stream contract:
  `InferenceSessionsClient`, `ServerBackedMessageFacet`, summary/overflow helpers и остальные живые production call-sites, которые ещё держат terminal-only inference API.
- [x] Добавить compat boundary для выпила legacy realtime/client paths:
  host должен уметь явно отвечать `unsupported event` / protocol mismatch ошибкой с user-facing guidance уровня "update the Mac app / client app", вместо silent ignore или fallback.
- [x] После compat boundary удалить legacy top-level realtime/client paths, которые больше не поддерживаются новым event-only contract, не оставляя параллельный execution flow для старого API.
- [x] Добавить realtime round-trip для client-side tool execution:
  host отправляет `tool.execute.request`, client исполняет tool локально, client возвращает `tool.execute.result`, host продолжает provider loop с append-back.
- [x] Добавить host-side pending execution state, correlation, cancel/timeout semantics для `tool.execute.request/result` без отдельного legacy execution path.
- [x] Добавить end-to-end `tool.execute.cancel` для `server-backed` client tools:
  per-response cancellation на host должна останавливать pending broker request, отправлять client-side cancel сигнал и завершать удалённое tool execution без ожидания timeout/disconnect.
- [x] После миграции верхнего слоя удалить terminal-only bridge API и adapters:
  `createResponse()` / `sendTurn()` на capability/session слое, `LlmResponseResultCollector` и другие helper-ы, которые существуют только для сворачивания `AsyncStream<InferenceEvent>` обратно в `LlmResponseResult`.
- [ ] Зафиксировать rollout policy для client-advertised tools (`current_date_time`, `nearby_places` и следующие tools) поверх уже реализованного `server-backed` round-trip, без host-side surrogate execution.

Provider-specific investigation note:

- `Ollama`
  tool loop активируется только когда provider возвращает native `message.tool_calls`.
  Если модель печатает JSON-вызов tool (`{"name":"...","arguments":{...}}`) в `message.content`, текущий runtime трактует это как обычный assistant text и сохраняет как terminal message.
  Это не persistence bug, а mismatch provider response contract; silently парсить произвольный JSON из assistant text как tool call не нужно без отдельного согласованного правила.

Implementation note for 5.7:

- compat boundary для unsupported realtime events идёт перед `tool.execute.request/result`, чтобы выпил legacy client/server paths не ломал mixed-version сценарий молча.
- `server-backed` client-tool round-trip и cleanup верхнего terminal bridge нужно делать одним инкрементом.
- Если сначала оставлять `LlmResponseResult`-based top-level callers живыми, а поверх них добавлять remote `tool.execute.request/result`, придётся дублировать orchestration и поддерживать два execution flow.
- Поэтому cleanup здесь считается частью перехода на нормальный distributed tool-execution flow, а не отдельной косметической задачей.

## Что не входит в эту задачу

- MCP execution/discovery runtime.
- Реальное выполнение конкретных tools/executors (включая `nearby_places`) и продуктовый tool set beyond architecture/runtime groundwork.
  follow-up: [docs/tasks/nearby-places-tool.md](/Users/super/git/valdis-swift/docs/tasks/nearby-places-tool.md)
- Массовый product rollout client-advertised tools beyond отдельно согласованной rollout policy.

## Rollout Boundary

- Текущая задача выполняется в dev-ветке и не считается production-ready сама по себе.
- Реализация `current_date_time` уже выполнена отдельной follow-up задачей и закрыла baseline для live executor wiring.
- Реализация конкретного tool-а (`nearby_places`) также выполняется отдельно в dev-ветке как follow-up задача.
- Базовый `server-backed` distributed execution path для client tools реализован; отдельно остаётся policy-level rollout конкретных client-advertised tools.
- В production tool execution / tool enablement не должны уходить, пока не будут завершены обе задачи:
  [docs/tasks/tools.md](/Users/super/git/valdis-swift/docs/tasks/tools.md) и [docs/tasks/nearby-places-tool.md](/Users/super/git/valdis-swift/docs/tasks/nearby-places-tool.md).
- Базовый live-tool follow-up:
  [docs/tasks/current-date-time-tool.md](/Users/super/git/valdis-swift/docs/tasks/current-date-time-tool.md)

## Acceptance

- Есть отдельная вкладка `Settings > Tools` с нужными секциями и правилами доступности.
- Есть глобальный `Use tools`; если он выключен, остальные tools settings скрыты и runtime tools не используются.
- В phase 1 клиентская секция local tools поддерживает multi-select, а первой зарегистрированной tool в UI/policy/catalog является `nearby_places`.
- Есть persisted settings model для `Use tools`, local tools, `Use server tools` и raw MCP JSON.
- MCP JSON editor валидирует конфиг, но этот JSON пока не участвует в runtime.
- После успешного handshake клиент умеет отправлять `client.tools.updated` с `toolsEnabled` и effective snapshot.
- Изменение tools settings во время активной session приводит к повторной отправке `client.tools.updated` с обновлённым полным snapshot.
- Сервер умеет хранить snapshot client tools на уровне текущей realtime session.
- Merge policy уже работает на уровне execution-path catalog assembly и не требует от клиента знания local tools текущего runtime.
- Provider-facing tool execution считается завершённым только вместе с inbound tool-call handling, tool executor contract и provider-specific append-back loop.
- Для `server-backed` client tools acceptance требует отдельного remote execution/result round-trip; host-only execution path не считается достаточным.
- Реальное выполнение конкретных tools, включая `nearby_places`, остаётся вне текущего acceptance.
  follow-up task: [docs/tasks/nearby-places-tool.md](/Users/super/git/valdis-swift/docs/tasks/nearby-places-tool.md)
- Первый реальный live tool `current_date_time` уже реализован отдельной follow-up задачей.
  follow-up task: [docs/tasks/current-date-time-tool.md](/Users/super/git/valdis-swift/docs/tasks/current-date-time-tool.md)

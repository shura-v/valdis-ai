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
- Фаза 1 поддерживает multi-select для локальных client tools, но первая реально реализованная tool в этом наборе — `location`.
- Клиент не знает и не показывает список server-local tools.
- `Use server tools` только разрешает серверу добавлять свои local tools в inference catalog.
- При конфликте имени tool приоритет у client tool.
- MCP settings уже редактируются и валидируются в phase 1, но сам MCP JSON пока не участвует в runtime execution.
- MCP settings сохраняются независимо, но не используются, если включен `Use server tools`.
- Session-level tool catalog клиента отправляется отдельным event после успешного handshake, а не через `conversation.response.create`.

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
- [x] Первая реально доступная local tool в phase 1 — `location`.
- [x] Под каждым local tool показывать краткий explanatory text.
- [x] Для tools, зависящих от системных permissions, под toggle показывать пояснение, что доступ нужно отдельно подтвердить в permission prompt системы.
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

#### 5.5 Provider-facing tool execution

- [ ] Включить provider-facing tool execution для `OpenAICompatible`.
- [ ] Включить provider-facing tool execution для `Anthropic`.
- [ ] Включить provider-facing tool execution для `Ollama`.
- [ ] Включить provider-facing tool execution для `AppleFoundationModels`.

## Что не входит в эту задачу

- [ ] MCP execution/discovery runtime.
- [ ] Реальное выполнение конкретных tools/executors (включая `location`) и продуктовый tool set beyond architecture/runtime groundwork.

## Acceptance

- Есть отдельная вкладка `Settings > Tools` с нужными секциями и правилами доступности.
- Есть глобальный `Use tools`; если он выключен, остальные tools settings скрыты и runtime tools не используются.
- В phase 1 клиентская секция local tools поддерживает multi-select, а первой зарегистрированной tool в UI/policy/catalog является `location`.
- Есть persisted settings model для `Use tools`, local tools, `Use server tools` и raw MCP JSON.
- MCP JSON editor валидирует конфиг, но этот JSON пока не участвует в runtime.
- После успешного handshake клиент умеет отправлять `client.tools.updated` с `toolsEnabled` и effective snapshot.
- Изменение tools settings во время активной session приводит к повторной отправке `client.tools.updated` с обновлённым полным snapshot.
- Сервер умеет хранить snapshot client tools на уровне текущей realtime session.
- Merge policy уже работает на уровне execution-path catalog assembly и не требует от клиента знания local tools текущего runtime.
- Реальное выполнение конкретных tools, включая `location`, остаётся вне текущего acceptance.
- Provider-facing tool execution остаётся follow-up scope и не считается частью текущего acceptance.

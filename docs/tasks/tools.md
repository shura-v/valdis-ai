# LLM tools architecture

Статус: активная задача.

## Контекст

- Нужна поддержка tools для LLM в два этапа.
- Первый этап: first-party локальные tools, максимально нативные, только на Apple/Swift API.
- Первый целевой сценарий: пользователь гуляет с iPhone и спрашивает что-то вроде "что рядом интересного?".
- Второй этап: поддержка MCP серверов с динамическим discovery списка tools и их использованием в prompt/inference loop.
- В проекте уже есть хорошие швы для этого: `LlmCapability`, `PromptEnvelope`, `InferenceSessionsClient`, `CapabilitySessionRegistry`, realtime client/server split.

## Цель

- Ввести единый внутренний tool contract для всех LLM provider'ов.
- Не привязывать базовую архитектуру tools к function-calling API конкретного провайдера.
- Отделить execution domain:
  - device-local tools на iPhone,
  - host-local tools на Mac,
  - MCP tools как внешний динамический источник.
- Реализовать первый production use case через native Apple stack без широкого рефакторинга.

## Основные решения

- Tools на продуктном уровне считаются одной сущностью, но на runtime-уровне это разные execution domains с разными trust boundary.
- Первый этап не должен строиться вокруг MCP и не должен требовать generic внешнего protocol layer раньше времени.
- Первый этап не должен зависеть от "native tools" конкретного LLM backend. Базовый loop должен жить на уровне приложения, а не внутри одного provider SDK.
- Для кейса с геопозицией источник истины находится на iPhone, а не рядом с LLM на Mac. Значит, tool execution обязан поддерживать device-local вызов через текущий realtime split.
- Никаких silent fallback: если permission, location fix или поиск недоступны, модель и UI получают явную контролируемую ошибку.

### Design stance: MCP-compatible, not MCP-dependent

- Внутренний `ToolDefinition` / `ToolCall` / `ToolResult` является source of truth для tools внутри приложения.
- MCP рассматривается как внешний backend discovery/execution, а не как каноническая архитектура всех tools.
- First-party local tools не должны зависеть от MCP transport, MCP session lifecycle или MCP-specific abstractions.
- Local и MCP tools по возможности используют один app-owned contract.
- Schema и structured results должны маппиться в MCP, но Phase 1 runtime не должен проходить через MCP.
- Архитектура должна позволять позже адаптировать first-party tools к MCP, но не моделировать first-party runtime как "MCP internally" по умолчанию.

### Почему

- Это сохраняет Phase 1 минимальным и нативным для Apple/Swift runtime.
- Это удерживает явную trust boundary между локальным исполнением и внешними MCP tools.
- Это не заставляет permission-sensitive device-local flows проходить через преждевременный generic protocol layer.
- Это уменьшает blast radius для первого production tool и realtime-пути iPhone ↔ Mac.

## Target architecture

### 1. Internal tool contract

- [ ] Ввести внутренние `Sendable` типы для tools:
  - `ToolDefinition`
  - `ToolInputSchema`
  - `ToolCall`
  - `ToolResult`
  - `ToolExecutionError`
  - `ToolExecutionDomain`
- [ ] `ToolExecutionDomain` минимум:
  - `.deviceLocal`
  - `.hostLocal`
  - `.mcp`
- [ ] В `ToolDefinition` добавить `isExposedToRemoteClient`, чтобы отдельно управлять доступностью tool для server-backed client flow.
- [ ] Tool definitions должны быть app-owned и provider-agnostic.
- [ ] Tool results должны быть typed/structured, а не строковыми blob-ответами по умолчанию.
- [ ] User-facing ошибки tool execution маппить в `AppError` на границе catch site.

### 2. Tool registry and routing

- [ ] Добавить единый `ToolRegistry`/`ToolCatalog`, который собирает доступные tools для текущего inference context.
- [ ] Добавить `ToolRouter`, который выбирает executor по `ToolExecutionDomain`.
- [ ] Не зашивать tool list внутрь отдельных `LlmCapability` реализаций.
- [ ] Доступность tools должна зависеть от runtime-контекста и `isExposedToRemoteClient`:
  - на iPhone доступны device-local tools,
  - на Mac доступны host-local tools,
  - при активной MCP session доступны MCP tools,
  - не все `hostLocal` tools обязаны экспонироваться удалённому клиенту.

### 3. Tool execution loop

- [ ] Ввести app-level tool loop поверх текущего inference pipeline.
- [ ] Минимальный контракт loop:
  - собрать доступные tools,
  - отдать их модели,
  - принять tool call,
  - выполнить tool,
  - подмешать tool result в следующий LLM turn,
  - завершить финальным assistant response.
- [ ] Loop должен быть общим для локальных и server-backed LLM flows.
- [ ] Capability-specific native function/tool calling можно поддержать позже как transport optimization, но не как единственный путь.

### 4. Realtime/device split

- [ ] Для `deviceLocal` tools в server-backed режиме tool call должен исполняться на iPhone, а не на Mac host.
- [ ] Добавить realtime contract для:
  - server -> device: request tool execution,
  - device -> server: tool result / tool error.
- [ ] Не протаскивать location/business semantics в generic realtime transport beyond tool payloads.
- [ ] Сохранить invariant single active session per capability; tools не должны вводить новый parallel session identity layer.

## Phase 1 — Native local tools

### Scope

- [ ] Реализовать только внутренний tool contract, tool loop и один first-party tool для nearby discovery.
- [ ] Не внедрять MCP transport/session/discovery в этой фазе.
- [ ] Не расширять задачу до большого набора tools "на будущее".

### First tool: nearby discovery

- [ ] Завести один first-party tool, например `discover_nearby`.
- [ ] Input schema минимально:
  - свободный user intent/query,
  - опционально category,
  - опционально radius.
- [ ] Output schema минимально:
  - current area summary,
  - список places с названием, категорией, distance, координатами, адресной строкой,
  - diagnostics metadata для логов/debug.

### Native Apple implementation

- [ ] Координаты получать через `CoreLocation`.
- [ ] Nearby search делать через `MapKit` / `MKLocalSearch`.
- [ ] Human-readable area при необходимости собирать через `CLGeocoder`.
- [ ] Не использовать сторонние SDK, web API или серверные геосервисы для Phase 1.

### Permission and UX policy

- [ ] Если location permission не выдан, tool возвращает явную ошибку.
- [ ] Если текущая позиция не определилась, tool возвращает явную ошибку.
- [ ] Если nearby search вернул пустой список, это валидный `ToolResult`, а не fallback.
- [ ] UI показывает controlled error через `AppError.summary/recovery`, без `localizedDescription`.

### Runtime placement

- [ ] На device-local standalone/in-device flow tool исполняется локально на текущем устройстве.
- [ ] На server-backed flow для iPhone -> Mac tool исполняется на iPhone и возвращается в Mac-hosted inference loop через realtime.
- [ ] Не переносить location resolution на Mac для этого use case.

### Suggested minimal increment

- [ ] Сначала реализовать только read-only flow без background refresh, caching или subscriptions.
- [ ] Сначала поддержать один tool call на inference cycle, если это уменьшает blast radius.
- [ ] Сначала ограничиться chat text mode, без voice-specific branching.

## Phase 2 — MCP tools

### Scope

- [ ] Добавить MCP как новый source tool definitions и новый execution backend.
- [ ] Использовать тот же внутренний `ToolDefinition` / `ToolCall` / `ToolResult` contract.
- [ ] Не дублировать отдельную "MCP-only" tool architecture рядом с local tools.

### MCP architecture

- [ ] Добавить MCP session/client lifecycle отдельно от LLM provider lifecycle.
- [ ] Поддержать discovery списка tools и их schema.
- [ ] Маппить MCP tools в внутренний registry/catalog.
- [ ] Выполнение MCP tool call делать через отдельный executor, который возвращает тот же `ToolResult`/`ToolExecutionError`.
- [ ] Ошибки handshake/discovery/execution маппить в отдельные nested `AppError` codes.

### Security and boundaries

- [ ] Явно фиксировать trust boundary: MCP tool outputs считаются внешними данными.
- [ ] Не давать MCP менять внутренние domain models напрямую.
- [ ] Не смешивать MCP session identity с capability session identity.
- [ ] Логи должны различать local tool и MCP tool execution.

## Предлагаемые новые слои

- [ ] `Core/Tools/`:
  - contract types,
  - registry/router,
  - loop orchestration,
  - error mapping.
- [ ] `Core/Tools/Local/`:
  - first-party tool definitions,
  - Apple-native executors.
- [ ] `Core/Tools/MCP/`:
  - session/discovery/executor layer для второго этапа.
- [ ] `ServerRuntime/`:
  - realtime events для device-local tool execution в server-backed flow.

## Invariants

- Никаких silent fallback для business/user-facing tool data.
- Никаких implicit caches или short-circuit reuse без отдельного согласования.
- Один внутренний tool contract для local и MCP flows.
- `ToolExecutionDomain` определяет место исполнения, а не факт exposure удалённому клиенту.
- Tool architecture не должна ломать текущий capability/session split.
- Tool execution ошибки должны быть контролируемыми и user-facing через `AppError`.
- Первый этап остаётся минимальным: один tool, один execution path, без массовой переработки providers.

## Open questions before implementation

- [ ] В каком именно слое удобнее держать app-level tool loop: рядом с `InferenceRunner` или как отдельный orchestration layer поверх `LlmSession`?
- [x] В Phase 1 достаточно общего app-owned tool loop с provider-specific adapters на границе `LlmCapability`; orchestration semantics не переносим внутрь provider SDK/API.
- [ ] Какой точный realtime event contract минимален для device-local tool roundtrip без лишней общей абстракции?
- [ ] Нужен ли явный user consent gate на каждый location tool call, или достаточно системного location permission + явного user prompt?

## Acceptance

- В кодовой базе есть единый внутренний tool contract, не привязанный к конкретному LLM provider.
- Первый nearby/location use case реализуем через Apple-native API без сторонних сервисов.
- В server-backed режиме iPhone device-local tools реально исполняются на iPhone, а не на Mac.
- MCP добавляется как второй этап поверх того же контракта, а не как параллельная архитектура.
- В первом этапе нет широкого рефакторинга всех providers и нет speculative abstraction beyond tool contract/loop/router.

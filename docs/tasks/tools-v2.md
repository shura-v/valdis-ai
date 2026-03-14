# Tools V2

Статус: активная архитектурная задача.

## Зачем нужен этот документ

`docs/tasks/tools.md` фиксирует, как инкрементально собиралась текущая система tools:
UI, persisted settings, session snapshot, tool loop, server-backed round-trip.

Этот документ нужен для другого:

- зафиксировать цельную конечную модель;
- убрать двусмысленность между tool policy, transport plumbing и tool internals;
- описать, какие сущности остаются owners, а какие роли считаются ошибочными и должны быть вычищены;
- зафиксировать единый error contract и lifecycle semantics для всех следующих tools.

## Проблема

Сейчас tools runtime функционально уже работает, но архитектурно собран из нескольких слоёв, которые росли по этапам:

- settings / `client.tools.updated`;
- host-side tool loop;
- client-owned execution round-trip;
- первые live tools.

Из-за этого появились смешанные ответственности:

- session-level policy и execution lifecycle живут рядом, но не всегда отделены;
- transport semantics местами диктуют policy;
- tool-specific availability местами протекает в session/runtime owner;
- error contract формально должен быть единым через `AppError`, но код всё ещё местами живёт через системные ошибки и ad-hoc mapping.

Главная цель V2:

- не добавлять ещё один слой поверх существующего;
- а выпрямить ownership и зафиксировать один непротиворечивый contract.

## Основные принципы

- Один app/runtime error contract: только `AppError`.
- Новая error-semantics добавляется только через scoped cases в `AppErrorCode`.
- Tool runtime не придумывает отдельные error models.
- Tool lifecycle и tool business logic разделены.
- Один owner lifecycle для client-owned tools лучше, чем размазанная ответственность.
- Tool-specific availability не должна жить в lifecycle owner.
- Advertised snapshot refresh orchestration не должна жить в lifecycle owner.
- Persisted settings выражают user intent; runtime admission опирается на advertised snapshot.
- Revoke/cancel policy централизована и не размазывается по тулзам.
- Tool implementation не знает про transport, session ownership и revoke policy.

## Целевая модель

### 1. Layers

Система делится на пять уровней.

#### A. Tool definition / availability

Этот слой отвечает только за:

- stable tool identity;
- user-facing definition;
- input/output contract;
- вычисление effective availability для конкретной session;
- permission/capability calculation для конкретной tool.

Он не отвечает за:

- active execution;
- transport;
- cancel;
- provider append-back.

Правило для availability calculation:

- каждая tool обязана участвовать в availability/permission calculation;
- если permissions/capabilities для этой tool не релевантны, её implementation возвращает тривиальное `true`;
- coordinator не знает, какие именно permissions нужны конкретной tool;
- `ClientToolDefinitionCatalog` собирает advertised snapshot, используя `ClientToolRegistry` и concrete availability check у самой tool.

Примеры данных этого слоя:

- `id`
- `name`
- `display_name`
- `description`
- `input_schema`
- `execution_policy`
- `enabled`

Важно:

- `id` это persistence identity;
- `name` это canonical runtime/protocol identity;
- `name` обязан быть namespaced, чтобы runtime merge/admission/revoke не зависели от локальных совпадений имён;
- примеры: `valdis.nearby_places`, `mcp.server1.search`, `mcp.server2.search`;
- merge/admission работают по `name`;
- `display_name` и прочий user-facing naming не участвуют в policy/admission/revoke;
- UI и persistence не должны зависеть от transport semantics.

#### B. Advertised snapshot

Это session-level snapshot, который клиент реально отправил серверу через `client.tools.updated`.

Именно он является source of truth для admission inbound `tool.execute.request`.

Важно:

- не current settings;
- не current permission state сами по себе;
- не “что tool мог бы быть сейчас”;
- а именно последний успешно advertised snapshot.

`client.tools.updated` влияет на:

- future admission;
- revoke semantics для уже running executions.

#### C. Lifecycle owner for client-owned tools

Это один owner, а не набор размазанных helper-ов.

Он отвечает за:

- хранение advertised snapshot;
- admission inbound `tool.execute.request`;
- tracking active executions;
- revoke policy;
- outbound cancel intent;
- serialization `tool.execute.result`.

Он не должен отвечать за:

- tool-specific availability rules;
- tool business logic;
- provider-specific append-back;
- mapping system capability details по отдельным tool domains.

Текущий кандидат на этот owner:

- [ClientToolsSessionCoordinator.swift](/Users/super/git/valdis-swift/Valdis/Core/Infrastructure/Networking/Realtime/ClientToolsSessionCoordinator.swift)

Но V2 фиксирует не “этот файл навсегда”, а именно ownership.
Один lifecycle owner сохраняем. Размазывать ownership по мелким типам нельзя.

#### D. Host-side distributed execution broker

Host-side broker нужен только для distributed execution semantics:

- отправить `tool.execute.request`;
- дождаться `tool.execute.result`;
- сопоставить `request_id` / `tool_call_id` / `tool_name`;
- применить timeout;
- применить remote cancel;
- вернуть normalized `ToolExecutionOutcome` в host tool loop.

Он не должен знать:

- почему tool advertised;
- почему tool revoked;
- какие permissions нужны tool;
- как tool устроен внутри клиента.

Текущий owner:

- [ClientToolExecutionBroker.swift](/Users/super/git/valdis-swift/Valdis/Core/Infrastructure/Networking/Realtime/ClientToolExecutionBroker.swift)

#### E. Tool implementation

Сама тулза отвечает только за своё business execution:

- validation input;
- вызов platform/service API;
- mapping raw platform outcome в `AppError`;
- формирование structured tool result;
- корректную propagation cancellation.

Тулза не должна:

- проверять advertised snapshot;
- проверять session revoke policy;
- принимать решения про response cascade;
- лезть в transport.

## Ownership по сущностям

### Оставляем как owners

- `ClientToolRegistry`
  runtime registry client-owned tools.
- `ClientToolDefinitionCatalog`
  собирает advertised snapshot и `ToolDefinitionDTO`; concrete availability check остаётся в самой tool.
- `ClientToolsSessionCoordinator`
  единый lifecycle owner client-owned tools.
- `ClientToolExecutionBroker`
  host-side distributed execution broker.
- `InferenceRunner` tool loop
  orchestration provider step -> tool execution -> append-back -> continuation.
- конкретные tools (`CurrentDateTimeTool`, `NearbyPlacesTool`, следующие)
  только business execution + `AppError` mapping.

### Не должны быть owners tool lifecycle

- `LocalMessageFacet`
  это entry point conversation lifecycle, а не tool-lifecycle policy owner.
- `RealtimeRoutes`
  это transport/router layer, а не tool policy.
- provider capabilities
  они знают про native provider tool-call parsing и append-back, но не про client tools policy.

## Admission / revoke / execution

Это три разные фазы. Их нельзя смешивать.

### Admission

Admission решает только один вопрос:

- можно ли принять inbound `tool.execute.request` в исполнение.

Admission опирается только на advertised snapshot.

Правило:

- если tool не был advertised как enabled, execution не стартует;
- это не recoverable tool-result;
- это lifecycle/policy rejection.

### Execution

Execution начинается только после admission.

После старта execution semantics принадлежат:

- lifecycle owner;
- tool implementation;
- cancellation model.

Execution не должен заново валидировать advertised snapshot “на каждом await”.

Запрещено:

- `if toolStillEnabled` перед каждым await;
- `if permissionChanged` внутри business logic тулзы как policy gate;
- локальные revoke-checks, размазанные по коду tools.

### Revoke

Revoke это не часть tool business logic.

Revoke-trigger:

- новый `client.tools.updated`, после которого tool исчез из advertised enabled set;
- либо другой session-level capability revoke, который policy считает equivalent revoke для running execution.

Revoke-policy:

- lifecycle owner находит active executions, попавшие под revoke;
- отменяет их task локально;
- отправляет cancel intent вверх;
- текущий response/tool cascade завершается как cancelled, а не как recoverable tool result.

Тулза в этот момент должна только корректно получить `CancellationError`.

## Wire contract

### `client.tools.updated`

Это session-level state update, а не conversation command.

Он задаёт:

- что клиент advertised серверу;
- какие tools считаются enabled для future admission;
- где проходит revoke boundary для running executions.

### `tool.execute.request`

Это host -> client distributed execution request.

Он не несёт current client policy.
Он опирается на то, что policy already decided by advertised snapshot.

### `tool.execute.result`

Это client -> host structured outcome.

Он должен нести:

- `success`
- `recoverable`
- `failure`

И machine-readable `AppError` metadata через realtime payload details.

### `tool.execute.cancel`

Целевая модель:

- это dedicated per-tool distributed cancel intent.

Server -> client путь уже существует.
Client -> server equivalent должен быть естественным продолжением той же модели, а не отдельной самодельной семантикой.

Пока нет полноценного client -> server per-tool cancel, coarse fallback допустим только как временная transport мера, но не как целевая архитектура.

Цель V2:

- unified cancellation intent на уровне tool execution;
- conversation-level blind cancel не должен оставаться основным revoke transport навсегда.

## Error contract

### Единое правило

В app/runtime code используется только `AppError`.

Допустимы только:

- `AppError(code: ..., context: ..., details: ...)`
- `AppError.from(error, context:)` на boundary ingest внешней ошибки

Недопустимо:

- вводить новые parallel error types для runtime/user-facing semantics;
- создавать synthetic `NSError`;
- строить business/runtime contract на raw `CLError`, `NSError`, provider-local domains.

### Boundary rule

Raw system/provider error может существовать только как вход в boundary:

- `CLLocationManager`
- `MKLocalSearch`
- networking stack
- provider SDK

После boundary по системе идёт только `AppError`.

### Recoverable vs fatal

Recoverable/fatal не решаются общим хаотичным `switch` по raw errors где попало.

Источник истины:

- tool boundary формирует `ToolExecutionOutcome`;
- runtime исполняет lifecycle;
- provider loop использует normalized semantics.

Если semantics не хватает:

- добавляем scoped case в `AppErrorCode`;
- не создаём новый error model.

## Что не нравится в текущем состоянии

### 1. Tool-specific availability протекает в lifecycle owner

Сейчас [ClientToolsSessionCoordinator.swift](/Users/super/git/valdis-swift/Valdis/Core/Infrastructure/Networking/Realtime/ClientToolsSessionCoordinator.swift) пересчитывает snapshot из settings + `locationAuthorization`.

Это не целевая модель.

Coordinator должен получать уже готовый effective snapshot, а не знать, почему `nearby_places` enabled/disabled.
Permission calculation должна быть общей частью tool availability layer для всех tools, а не special-case логикой coordinator-а.

### 2. Revoke transport пока coarse-grained

Сейчас revoke может завершать весь response cascade через conversation-level cancel.

Это допустимо как промежуточный path, но это не end-state.

Целевая модель:

- cancel intent должен быть tool-execution-scoped;
- conversation cancel не должен быть единственным способом сказать “этот distributed tool execution больше не нужен”.

### 3. Host/client cancellation semantics асимметричны

Server-side broker уже живёт в request/result/cancel модели, а client-side revoke пока частично опирается на более грубый response-level path.

V2 должен выровнять это в одну модель.

### 4. OS-backed async adapters хрупкие

`CurrentLocationClient` и похожие adapters по своей природе содержат:

- delegate -> async bridge;
- transient platform errors;
- cancellation race;
- cleanup races.

Это нормально как platform adapter layer, но именно поэтому они должны оставаться тонкими и сразу маппить всё в `AppError`/tool semantics, а не разносить platform semantics дальше по системе.

## Что должно уйти

- Synthetic `NSError` как рабочая ошибка в app/runtime code.
- Parallel runtime error languages рядом с `AppError`.
- Tool-specific availability logic внутри lifecycle owner.
- Local revoke checks внутри tools.
- Host-side surrogate execution для client-advertised tools.
- Размазывание tool lifecycle ownership между router, facet, provider и coordinator одновременно.

## Что оставляем намеренно

- Один lifecycle owner для client-owned tools.
- Host-side distributed execution broker как отдельный owner.
- Tool-specific business logic внутри самих tools.
- Provider-specific append-back semantics внутри provider integrations.

## Инкременты V2

### 1. Error cleanup

- [x] Убрать synthetic `NSError` из tools/runtime/realtime path.
- [x] Убрать parallel error-semantics там, где она заменяет `AppError`.
- [x] Для недостающих случаев добавить scoped `AppErrorCode` cases.

### 2. Availability cleanup

- [x] Вынести effective availability calculation из lifecycle owner.
- [x] Оставить concrete availability/permission check в самой tool; tools без permission requirements возвращают тривиальное `true`.
- [x] Оставить coordinator только advertised snapshot + admission + revoke + result/cancel orchestration.

### 3. Revoke/cancel unification

- [ ] Зафиксировать один cancellation intent для distributed tool execution.
- [ ] Перестать считать conversation-level cancel целевой моделью для tool revoke.
- [ ] Довести symmetric client/server cancel semantics.

### 4. Tool rollout completion

- [ ] Довести `nearby_places` до полного V2 contract как первого живого примера.
- [ ] После этого использовать ровно тот же pattern для следующих tools без исключений.

## Acceptance

- Tool lifecycle имеет одного явного owner-а на клиенте.
- Admission опирается только на advertised snapshot.
- Revoke централизован и не размазан по tool implementations.
- Tool implementations не знают про session-level policy.
- Host-side distributed execution живёт в request/result/cancel модели без surrogate execution.
- Во всём tools runtime app/runtime error contract выражен только через `AppError`.
- Для каждого нового tool runtime pattern повторяется без локальных исключений.

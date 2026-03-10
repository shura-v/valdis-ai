# Tools UI-first

Статус: активная задача.

## Контекст

- `Tools` это отдельная вкладка в `Settings`.
- Пользователь управляет локальными tools текущего runtime.
- При подключении к серверу есть только общий чекбокс `Use server tools`.
- MCP servers редактируются как валидный JSON-конфиг для MCP servers и не используются при включенном `Use server tools`.
- Перед реализацией tool loop сначала нужно зафиксировать UI, persisted settings и session-level propagation client tools.

## Цель

- Сначала реализовать `Settings > Tools` как source of truth для tool policy.
- После handshake отправлять на сервер session-level snapshot client tools.
- На сервере собирать runtime `ToolCatalog` из client tools, server-local tools и позже MCP tools по простой merge policy.
- Не начинать с полной tool-loop архитектуры, пока не зафиксирован пользовательский flow.

## Основные решения

- `Tools` это отдельная вкладка в `Settings`, а не вторичный экран внутри provider setup.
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
- Инкремент 4: server-side session snapshot и merge policy.
- Execution boundary фиксируем в рамках phase 1 и не размываем между инкрементами.

### Инкремент 1. Settings surface

- [x] Добавить вкладку `Settings > Tools`.
- [x] Сделать обычную форму с секциями по аналогии с другими вкладками `Settings`.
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
- [x] `client.tools.updated` содержит полный snapshot доступных client tools для текущей session, включая как минимум `id`, `name`, `displayName`, `description`, `inputSchema` и `enabled`.
- [x] При изменении tools settings клиент повторно отправляет полный snapshot.
- [x] Для известных клиенту overlapping tools snapshot должен различать `enabled` и `disabled`, а не только присутствие/отсутствие tool в списке.
- [x] До получения `client.tools.updated` сервер считает, что client tools отсутствуют.
- [x] При disconnect snapshot client tools очищается.

### Инкремент 4. Server runtime merge policy

- [x] Сервер хранит текущий snapshot client tools рядом с realtime session state, только для текущего active connection.
- [ ] `ToolCatalog` для inference собирается по простой policy:
  - сначала `remoteClient`,
  - затем `local`, если включен `Use server tools`,
  - затем `mcp`, если этот режим позже активен.
- [ ] При одинаковом runtime name tool приоритет у `remoteClient`.
- [ ] Если клиент явно знает tool по runtime `name`, но пометил её как `disabled`, server-local tool с тем же `name` не должен подмешиваться.
- [ ] Stable `id` используется для persistence и локального сопоставления client tools; merge и conflict resolution выполняются по runtime `name`; `displayName` используется только в UI.
- [ ] Клиент не получает обратный список server-local tools.

### Phase 1 guardrails. Execution boundary

- [ ] `LocalMessageFacet` остаётся entry point для response execution.
- [ ] `LocalMessageFacet` отвечает только за conversation response lifecycle: history, state transitions, request/response ids, error application.
- [x] Session-level tools settings и `client.tools.updated` не должны идти через `LocalMessageFacet`.
- [x] Хранение client tool snapshot и server merge policy должно жить рядом с websocket/session state.
- [x] `client.tools.updated` остаётся session-level state, а не conversation-level command.
- [ ] Для tool events переиспользуется существующий `RealtimeEventEmitter`; отдельный `ToolEventEmitter` не вводим.
- [ ] Отдельная tools-side прослойка нужна не для transport, а для хранения client tool snapshot, pending tool calls и request/result correlation.
- [ ] Tools wiring должно идти через эту tools-side прослойку рядом с websocket/session state, а не через размазывание по `LocalMessageFacet` и связанным call-sites.
- [ ] Когда появится tool loop, `LocalMessageFacet` сможет вызывать отдельный tool-aware runner, но не должен сам становиться registry/executor слоем.

## Что не входит в эту задачу

- [ ] MCP execution/discovery runtime.
- [ ] Дополнительные local tools beyond phase-1 client набор.
- [ ] Реализация полного `ToolCall` / `ToolResult` loop.
- [ ] Realtime roundtrip `conversation.tool.call.request/result`.
- [ ] Полный `Core/Tools/` каркас "на будущее".

## Acceptance

- Есть отдельная вкладка `Settings > Tools` с нужными секциями и правилами доступности.
- В phase 1 клиентская секция local tools поддерживает multi-select, а первой доступной tool является `location`.
- Есть persisted settings model для local tools, `Use server tools` и raw MCP JSON.
- MCP JSON editor валидирует конфиг, но этот JSON пока не участвует в runtime.
- После успешного handshake клиент умеет отправлять `client.tools.updated` с полным snapshot.
- Изменение tools settings во время активной session приводит к повторной отправке `client.tools.updated` с обновлённым полным snapshot.
- Сервер умеет хранить snapshot client tools на уровне текущей realtime session.
- Merge policy зафиксирована и не требует от клиента знания server-local tools.

# Device-only tools in realtime

Статус: активная задача.

## Контекст

- Сейчас `Use Server tools` позволяет host runtime подмешивать server local tools в server-backed realtime flow.
- Для `current_date_time` и location-based tools это даёт неверную семантику: tool может выполниться на Mac-host, хотя запрос пришёл с другого устройства.
- Локальный flow при этом должен остаться без изменений: там “локально” и есть нужный device context.
- Нужен минимальный guard без расширения blast radius на весь tool execution pipeline.

## Цель

- Ввести явный контракт `device-only` для tool definitions.
- Не позволять server host выполнять `device-only` tools для realtime-запросов от подключённого клиента.
- Не менять поведение локального flow.

## Scope

- Контрактный слой: `ToolDefinitionDTO`.
- Построение tool definitions из `ClientTool`.
- Realtime/server-backed merge path, где server local tools добавляются в runtime catalog.
- Только `current_date_time` и `nearby_places` как initial `device-only` tools.

## Не входит в эту задачу

- Любые изменения в реализации самих tool executor’ов, если можно обойтись metadata/routing-слоем.
- Изменение local tool execution semantics вне realtime path.
- Рефакторинг всей tool architecture.
- Новые fallback-механики.

## План

### Phase 1 — Contract

- [x] Добавить в `ToolDefinitionDTO` поле `is_device_only: Bool`.
- [x] Сделать decode/encode backward-compatible:
  - старые payload без поля должны читаться как `false`;
  - wire-format не должен ломать существующий realtime codec.
- [x] Прокинуть это поле в `ClientTool.definition(...)`.

### Phase 2 — Mark device-only tools

- [x] Зафиксировать источник истины для `device-only` metadata без лишнего дублирования.
- [x] Пометить `current_date_time` как `device-only`.
- [x] Пометить `nearby_places` как `device-only`.
- [x] Остальные tools оставить `false` по умолчанию.

### Phase 3 — Realtime routing rule

- [x] В server-backed realtime path не добавлять server local tools с `is_device_only == true`.
- [x] Правило должно применяться ко всем realtime/server-backed inference requests при формировании runtime catalog; локальный flow не трогаем.
- [x] Локальный flow не должен менять каталог tools и execution behavior.

### Phase 4 — Verification

- [x] Regression test: `device-only` tool не подмешивается host runtime в realtime flow.
- [x] Regression test: non-device-only server tool продолжает подмешиваться при `Use Server tools`.
- [x] Regression test: local flow по-прежнему видит и исполняет `device-only` tools локально.
- [x] Проверить codec coverage для `ToolDefinitionDTO.is_device_only`.

## Acceptance

- `current_date_time` и `nearby_places` объявлены как `device-only`.
- Для realtime/server-backed запроса host runtime не исполняет `device-only` tools локально.
- Для локального flow поведение не меняется.
- Wire contract обратносовместим.
- Изменение ограничено metadata/routing-слоем без лишнего расширения blast radius.

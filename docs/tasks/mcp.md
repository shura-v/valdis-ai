# MCP integration notes

Статус: активная задача.

## Зафиксированный текущий инкремент

- `mcp.json` больше не рассматривается как raw string в `UserDefaults`. Source of truth должен быть отдельным managed file в app support location через существующий app-support слой/класс, а не через хардкод пути в MCP/UI коде.
- Интерфейс `Tools` для MCP меняется: вместо встроенного multiline text field нужен компактный file-oriented UX с кнопками `Edit mcp.json` и `Reload`.
- `Edit mcp.json` открывает редактирование file-backed конфига; UI не должен владеть собственной runtime semantics MCP и не должен становиться местом хранения source of truth.
- `Reload` нужен как явное действие перечитывания/переоценки текущего `mcp.json` с диска, чтобы пользователь мог править файл вне приложения и затем вручную синхронизировать состояние.
- `MCPCommandResolver` становится обязательной границей между parsed config и запуском процесса: он получает typed server config, резолвит executable через locator layer, собирает итоговый `PATH`/env и отдаёт готовый launch plan в `MCPProcessLauncher`.

## Контекст

- Хотим поддержать command-based MCP servers через пользовательский JSON в настройках `Tools`.
- Формат конфигурации должен оставаться совместимым с привычным `mcpServers`-shape из LM Studio / Cursor / Claude-style конфигов.
- Основной runtime target сейчас — macOS. iOS не рассматриваем как платформу для локального запуска MCP-процессов.
- Для macOS не хотим строить запуск MCP вокруг постоянного `shell -lc ...`; shell-derived environment может быть только вспомогательным механизмом в будущем, но не базовой моделью.

## Базовые принципы

- `ToolsSettingsFeature` и экран setup отвечают только за запуск file-oriented edit/reload flow для `mcp.json` и за отображение validation state.
- Парсинг MCP-конфига, runtime validation, резолв команд и запуск процессов не должны жить в UI/TCA setup слое.
- MCP runtime должен быть отдельным infrastructure layer.
- Для Node-based серверов допускаем special handling, но общий launcher должен оставаться language-agnostic и уметь работать с произвольным `command + args + env`.
- Никаких silent business fallback. Если конфиг некорректный или команда неразрешима, это должно быть явным validation/runtime result.

## Предварительное разделение слоёв

### Setup / settings layer

- Не хранит raw MCP JSON в `UserDefaults` как source of truth.
- Даёт пользователю actions уровня файла: `Edit mcp.json` и `Reload`.
- Может показывать текущее validation/readiness state и путь/статус managed файла, если это полезно для UX.
- Показывает validation state пользователю.
- Не должен сам парсить и интерпретировать MCP runtime semantics глубже, чем это нужно для отображения статуса.

### MCP infrastructure layer

- Является source of truth для:
  - file-backed loading/saving `mcp.json` через app-support based storage;
  - parsing/config shape validation;
  - runtime readiness validation;
  - command resolution;
  - env/PATH preparation;
  - process launching.
- Не зависит от SwiftUI/TCA setup экранов.

### SetupAggregator

- Не должен дублировать низкоуровневую MCP validation logic.
- Может принимать уже готовый aggregated validation/readiness result из MCP layer и решать:
  - блокирует ли это setup;
  - это warning или hard error;
  - как этот статус показать в setup UX.

## Validation boundaries

Нужно различать минимум два вида валидации.

### 1. Config validation

- Проверка shape и структуры JSON.
- Примеры:
  - JSON синтаксически валиден;
  - есть `mcpServers`;
  - у server entry есть `command`;
  - `args` и `env` корректны по типам.

Эта валидация должна жить в MCP layer, а не в `SetupAggregator`.

### 2. Runtime readiness validation

- Проверка, можно ли реально попытаться запустить сервер из данного конфига.
- Примеры:
  - команда резолвится;
  - для `npx` найден usable Node toolchain;
  - собран корректный `PATH`;
  - launch prerequisites не нарушены.

Эта валидация тоже должна жить в MCP layer.

### 3. Setup-level interpretation

- `SetupAggregator` не должен перепроверять filesystem/process rules сам.
- Он должен интерпретировать готовый MCP validation result для UX:
  - blocking error;
  - non-blocking warning;
  - ready state.

## Предварительная структура MCP infrastructure

Названия пока не окончательные, но смысл слоёв фиксируем такой:

- `MCPServerConfig`
  - модель одной server entry после parse.
- `MCPConfigParser`
  - превращает сырой JSON в typed config model.
- `MCPConfigValidator`
  - shape/config validation.
- `MCPCommandResolver`
  - принимает typed server config;
  - резолвит `command` через locator/registry layer;
  - готовит `PATH`/env;
  - отдаёт готовый launch plan для `MCPProcessLauncher`.
- `MCPProcessLauncher`
  - запускает локальный процесс.
- `MCPServersClient`
  - dependency/facade для остального приложения.

## Node-specific policy

Node — частый, но не единственный сценарий. Поэтому:

- launcher в целом остаётся general-purpose;
- для Node-based команд допускается отдельный resolver/toolchain locator.

Предварительный порядок приоритета Node toolchain на macOS:

1. `nvm` latest
2. Homebrew default (`/opt/homebrew/bin`)
3. Homebrew concrete version (`/opt/homebrew/opt/node@*/bin`)
4. `fnm` latest

Дополнительно в общий fallback `PATH` включаем стандартные системные директории, включая `/usr/local/bin`, но это не должно автоматически делать `/usr/local/bin` приоритетным источником для `node` / `npx`.

## Shell policy

- Не делать постоянный MCP launch через shell.
- Предпочтительный путь: direct `Process` execution с заранее разрешённым executable path и явно собранным environment.
- Shell-derived `PATH` можно обсуждать только как fallback/import mechanism в будущем, но не как базовую модель исполнения.

## Что пока специально не фиксируем

- Конкретный API `MCPServersClient`.
- Формат runtime lifecycle/state machine для MCP-процессов.
- Политику keep-alive / restart / reconnect.
- Точный набор `AppErrorCode` для MCP.
- Blocking policy в setup UX.

Эти решения принимаем отдельными инкрементами после согласования слоя и validation boundaries.

## Phased implementation plan

Ниже — рабочий план реализации, разбитый на узкие фазы. Первая фаза должна дать нам живой end-to-end путь `mcp.json -> process -> initialize -> tools/list -> Setup UI`, чтобы на ней обкатать `swift-sdk` без раннего захода в общий tool runtime.

### Phase 1 — Setup inspection flow via `swift-sdk`

Цель фазы:
- поднять MCP server processes из `mcp.json`;
- выполнить `initialize` через `swift-sdk`;
- получить `tools/list`;
- показать серверы и их tools в `Tools` setup UI как read-only inspection state.

Чеклист:
- [ ] Добавить typed parsing layer для `mcp.json`:
  - `MCPServerConfig`
  - `MCPConfigParser`
- [ ] Уточнить contract `MCPConfigValidator`:
  - config-level validation остаётся отдельной от runtime validation;
  - malformed server entries блокируют reload ещё до запуска процесса.
- [ ] Реализовать `MCPProcessLauncher`:
  - принимает launch plan от `MCPCommandResolver`;
  - запускает `Process` без shell;
  - подготавливает `stdin` / `stdout` pipes для MCP stdio transport.
- [ ] Зафиксировать bridge к `swift-sdk`:
  - использовать `Client.connect(transport:)` как точку автоматического `initialize`;
  - не писать вручную lifecycle messages `initialize` / `notifications/initialized`;
  - использовать `Client.listTools()` для tool discovery.
- [ ] Реализовать `MCPServerSession`:
  - владеет `Process`;
  - владеет `Client`;
  - хранит `Initialize.Result`;
  - умеет загружать tools snapshot;
  - умеет корректно disconnect/teardown session.
- [ ] Ввести статусную модель для UI:
  - `idle`
  - `starting`
  - `initializing`
  - `connected`
  - `failed`
- [ ] Реализовать `MCPServersClient` как facade для setup/UI:
  - parse config;
  - resolve command;
  - launch process;
  - connect client;
  - load tools;
  - вернуть список server snapshots.
- [ ] Подключить snapshots в `ToolsSettingsFeature`:
  - `Reload` валидирует файл и затем перечитывает server sessions;
  - state хранит список MCP server rows и их статус.
- [ ] Расширить `ToolsSetupView`:
  - показывать список servers из `mcp.json`;
  - для каждого server показывать status, command summary и tools count;
  - disclosure/expand для списка tool names;
  - пока без toggles и без runtime execution.
- [ ] Явно не делать в этой фазе:
  - tool execution;
  - keep-alive/restart manager;
  - persistence пользовательских toggles;
  - интеграцию MCP tools в inference/tool loop.

### Phase 2 — User-facing enable/disable controls

Цель фазы:
- дать пользователю управление на двух уровнях:
  - server on/off;
  - individual tool on/off.

Принципы:
- `mcp.json` остаётся source of truth только для server definitions;
- user preferences не должны жить внутри `mcp.json`;
- effective tool set вычисляется как `server.enabled && tool.enabled`.

Чеклист:
- [ ] Ввести persistence для MCP user preferences отдельно от `mcp.json`:
  - server enabled flags;
  - tool enabled flags.
- [ ] Зафиксировать stable keys:
  - `serverName` из `mcpServers`;
  - `toolName` из `tools/list`.
- [ ] Добавить state/models для preferences:
  - `MCPServerPreference`
  - `MCPToolPreference`
- [ ] Обновить `MCPServersClient`/session snapshots:
  - считать effective enabled state для server/tool rows.
- [ ] Расширить `ToolsSetupView`:
  - server-level toggle;
  - per-tool toggles внутри disclosure;
  - summary вида `3 tools enabled of 5`.
- [ ] Зафиксировать default policy:
  - новые tools по умолчанию включены, если server включён.
- [ ] Пока ещё не подключать эти toggles к общему tool catalog приложения.

### Phase 3 — Runtime integration into app tool system

Цель фазы:
- превратить discovered MCP tools в реальные user-facing tools приложения.

Чеклист:
- [ ] Определить runtime model для effective MCP tools:
  - только enabled servers;
  - только enabled tools.
- [ ] Связать `MCPServersClient` с общим client tool catalog/runtime:
  - строить `ClientToolDefinition`-подобные представления для MCP tools;
  - не дублировать existing local tool machinery.
- [ ] Добавить execution path:
  - `tools/call` через активную `MCPServerSession`;
  - typed mapping результата в app tool output model.
- [ ] Продумать error surfacing:
  - server disconnected;
  - initialize failed;
  - tools/list failed;
  - tools/call failed.
- [ ] Добавить фильтрацию tool participation:
  - MCP tools не должны участвовать, если server/tool disabled;
  - local tools и MCP tools должны сосуществовать без отдельного special UI flow.
- [ ] Добавить focused tests на:
  - config parsing;
  - command resolution;
  - stdio client session boot;
  - tools listing;
  - enable/disable filtering;
  - runtime tool call path.

### Phase 4 — Optional lifecycle hardening

Эта фаза не обязательна для первого user-facing релиза MCP и должна идти только после working Phase 3.

Чеклист:
- [ ] Решить, нужны ли keep-alive MCP sessions или on-demand launch.
- [ ] Решить, нужен ли restart/backoff policy.
- [ ] Добавить richer readiness diagnostics в Setup UI:
  - config valid;
  - runtime reachable;
  - tools discovered;
  - tool count / failure reason.
- [ ] Рассмотреть поддержку не только tools, но и:
  - `resources`
  - `prompts`
- [ ] Отдельно решить, нужно ли использовать sampling/roots/elicitation capabilities из `swift-sdk`.

## Phase 1 concrete UI contract

Чтобы первая фаза не расползлась, фиксируем минимальный UI результат:

- `Reload` должен:
  - перечитать `mcp.json`;
  - провалидировать config;
  - попытаться поднять server sessions;
  - загрузить tools snapshots.
- `Tools` setup UI должен показывать:
  - server name;
  - current status;
  - command summary;
  - tools count;
  - expandable list of tool names.
- Если server не стартует или не инициализируется:
  - UI показывает failure state этого server row;
  - остальные server rows продолжают загружаться независимо.
- Если `mcp.json` валиден, но у конкретного server runtime failure:
  - это не должно притворяться config validation error;
  - это отдельный runtime status server row.

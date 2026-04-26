# MCP integration notes

Статус: активная задача.

## Контекст

- Хотим поддержать command-based MCP servers через пользовательский JSON в настройках `Tools`.
- Формат конфигурации должен оставаться совместимым с привычным `mcpServers`-shape из LM Studio / Cursor / Claude-style конфигов.
- Основной runtime target сейчас — macOS. iOS не рассматриваем как платформу для локального запуска MCP-процессов.
- Для macOS не хотим строить запуск MCP вокруг постоянного `shell -lc ...`; shell-derived environment может быть только вспомогательным механизмом в будущем, но не базовой моделью.

## Базовые принципы

- `ToolsSettingsFeature` и экран setup отвечают только за редактирование/сохранение MCP JSON и за отображение validation state.
- Парсинг MCP-конфига, runtime validation, резолв команд и запуск процессов не должны жить в UI/TCA setup слое.
- MCP runtime должен быть отдельным infrastructure layer.
- Для Node-based серверов допускаем special handling, но общий launcher должен оставаться language-agnostic и уметь работать с произвольным `command + args + env`.
- Никаких silent business fallback. Если конфиг некорректный или команда неразрешима, это должно быть явным validation/runtime result.

## Предварительное разделение слоёв

### Setup / settings layer

- Редактирует и сохраняет сырой `mcpServersJSON`.
- Показывает validation state пользователю.
- Не должен сам парсить и интерпретировать MCP runtime semantics глубже, чем это нужно для отображения статуса.

### MCP infrastructure layer

- Является source of truth для:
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
  - резолвит `command`, готовит `PATH`/env.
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

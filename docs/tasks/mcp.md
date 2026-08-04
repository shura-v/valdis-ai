# MCP integration

Статус: активная задача.

## Цель первого пользовательского инкремента

Реализовать единый путь:

`mcp.json -> local/remote transport -> initialize -> tools/list -> MCP setup UI`.

Phase 1 поддерживает:

- local MCP servers через stdio;
- remote MCP servers через Streamable HTTP;
- optional literal `env` для local servers;
- optional literal `headers` для remote servers;
- OAuth для remote servers;
- inspection серверов, server-level toggle и найденные tools в MCP-вкладке.

Tool execution и включение MCP tools в общий inference loop относятся к следующим фазам.

## Source of truth и file UX

- Source of truth — managed `mcp.json` в app support location через существующий app-support слой.
- Raw JSON не хранится в `UserDefaults`.
- MCP-вкладка предоставляет file-oriented actions `Edit mcp.json` и `Reload`.
- `Edit mcp.json` открывает managed file во внешнем редакторе.
- `Reload` перечитывает файл, валидирует его и пересобирает server inspection state.
- UI отображает результат MCP layer и не владеет parsing/runtime semantics.

## Canonical config shape

Корневой shape остаётся совместимым с распространённым `mcpServers`-форматом:

~~~json
{
  "mcpServers": {
    "local-search": {
      "command": "npx",
      "args": ["-y", "@example/search-mcp"],
      "env": {
        "API_KEY": "YOUR_LOCAL_API_KEY"
      }
    },
    "remote-api-key": {
      "url": "https://mcp.example.com/mcp",
      "headers": {
        "X-API-Key": "YOUR_API_KEY"
      }
    },
    "remote-bearer": {
      "url": "https://api.example.com/mcp",
      "headers": {
        "Authorization": "Bearer YOUR_GITHUB_PAT"
      }
    },
    "remote-oauth": {
      "url": "https://oauth.example.com/mcp"
    }
  }
}
~~~

Все имена серверов, URLs, package names и credentials в примере иллюстративны. Они не являются встроенными defaults или рекомендациями конкретных providers.

### Transport discrimination

- Entry с `command` — local stdio server.
- Entry с `url` — remote Streamable HTTP server.
- Одновременное наличие `command` и `url` является config error.
- Отсутствие обоих полей является config error.
- Canonical config не требует поля `type`.
- Legacy SSE transport не входит в Phase 1.

## Local server contract

Local entry поддерживает:

- required `command: String`;
- optional `args: [String]`;
- optional `env: [String: String]`.

Правила:

- `env` содержит только literal values из `mcp.json`.
- Shell/env interpolation отсутствует.
- Синтаксис `${shell.SOME_VAR}` не поддерживается.
- Keychain для local credentials в Phase 1 не используется.
- Local process запускается только на macOS.
- `MCPStdioProcess` выполняет resolved executable напрямую через `Process`, без постоянного shell wrapper.
- `stdin` и `stdout` передаются в `StdioTransport` из Swift SDK.

### Shell executable lookup

Shell используется только как executable locator для `npx`, `node`, `uvx`, `python` и других команд:

- lookup выполняется через user login/interactive shell;
- результатом lookup является resolved executable path и минимально необходимый executable search path;
- полный shell environment не читается;
- shell variables и shell credentials в MCP process не наследуются;
- process environment собирается из минимального системного окружения, resolved executable path и literal `env` из server entry;
- literal `env` применяется последним.

Текущее состояние кода:

- `DefaultExecutableLocator` резолвит absolute command напрямую;
- command name резолвится через user login/interactive shell;
- shell возвращает только effective `PATH`, включая fish и csh-family shells;
- Swift резолвит absolute executable path из полученного `PATH`;
- effective `PATH` содержит каталог найденного executable и системные директории.

## Remote server contract

Remote entry поддерживает:

- required `url: String`;
- optional `headers: [String: String]`.

Правила:

- `url` означает Streamable HTTP transport.
- `headers` содержит literal values из `mcp.json`.
- Env/shell interpolation в headers отсутствует.
- Keychain для static remote credentials в Phase 1 не используется.
- Пользовательские headers добавляются к каждому HTTP request.
- Значения sensitive headers не попадают в логи и user-facing diagnostics.
- SDK-owned MCP/HTTP headers не переопределяются пользовательским config.

### Static Authorization header

Entry может явно задавать статическую авторизацию:

~~~json
{
  "url": "https://api.example.com/mcp",
  "headers": {
    "Authorization": "Bearer YOUR_GITHUB_PAT"
  }
}
~~~

Для entry с пользовательским `Authorization`:

- header передаётся буквально;
- автоматический OAuth flow не запускается;
- terminal HTTP/auth errors отображаются как session failure от Swift SDK;
- Valdis не реконструирует `401`/`403` из SDK error strings.

Остальные headers, включая иллюстративный `X-API-Key`, могут использоваться совместно с OAuth.

## OAuth contract

OAuth является обязательной частью Phase 1 для remote MCP servers без пользовательского `Authorization` header.

Граница ответственности:

- MCP server публикует OAuth requirements через HTTP challenge и discovery metadata.
- Swift SDK выполняет Protected Resource Metadata discovery, Authorization Server/OIDC discovery, PKCE, CIMD/Dynamic Client Registration, token exchange, refresh и retry.
- Valdis предоставляет browser presentation, loopback callback и отображение authorization state.

Interactive flow:

1. Background reload/connect может использовать уже существующий in-memory token.
2. Background reload/connect не открывает browser автоматически.
3. Browser открывается только после пользовательского `Sign in`.
4. Valdis поднимает одноразовый loopback callback на `127.0.0.1:<port>`.
5. `OAuthAuthorizationDelegate` возвращает callback URL в Swift SDK.
6. SDK завершает code exchange и повторяет MCP request.
7. После успешной авторизации session выполняет `initialize` и `tools/list`.

Token policy Phase 1:

- используется SDK `InMemoryTokenStorage`;
- access/refresh tokens не записываются в `mcp.json`;
- Keychain не используется;
- перезапуск приложения требует повторной авторизации;
- `Disconnect` закрывает session;
- `Sign out` очищает in-memory OAuth state.

Valdis не дублирует HTTP challenge/retry state Swift SDK. Terminal authorization errors, которые SDK возвращает как общий `MCPError`, остаются session failures. Ручные OAuth endpoint overrides и pre-registered confidential client secrets не входят в Phase 1.

## Layer boundaries

### Setup / settings layer

- Запускает `Edit mcp.json`, `Reload`, `Sign in`, `Sign out`.
- Показывает server snapshots, status и tools inspection.
- Не парсит config и не создаёт transports.

### MCP infrastructure layer

- `MCPConfigFileClient` владеет managed file flow.
- `MCPConfigParser` превращает JSON в typed config.
- `MCPConfigValidator` валидирует shape и transport-specific fields.
- `MCPExecutableLocator` резолвит local command через shell executable lookup.
- `MCPStdioProcess` запускает local process и передаёт его pipes в SDK `StdioTransport`.
- Remote session напрямую создаёт SDK `HTTPClientTransport`.
- `MCPAuthorizationCoordinator` связывает Swift SDK с browser callback и authorization state.
- `MCPServerSession` владеет Swift SDK `Client`, transport и tools snapshot.
- `MCPServersClient` является facade для setup и последующей runtime integration.

### SetupAggregator

- Принимает готовый aggregated MCP readiness result.
- Интерпретирует его как blocking error, warning или ready state.
- Низкоуровневую filesystem/process/HTTP/OAuth validation не дублирует.

## Validation boundaries

### Config validation

- JSON синтаксически валиден.
- Root содержит `mcpServers` object.
- Каждая entry содержит ровно одно из `command` или `url`.
- Local entry читает `command`, optional `args` и optional `env`; используемые поля имеют корректные типы.
- Remote entry читает `url` и optional `headers`; используемые поля имеют корректные типы.
- Дополнительные root и entry fields разрешены и игнорируются.

Malformed config блокирует reload до запуска sessions.

### Runtime readiness

Local server:

- command успешно резолвится;
- executable можно запустить;
- stdio transport подключается;
- MCP initialization завершается.

Remote server:

- URL принимается HTTP transport;
- endpoint доступен;
- static headers применяются без переопределения SDK-owned headers;
- OAuth state явно отражён;
- MCP initialization завершается.

Runtime failure одной server entry не блокирует inspection остальных entries.

## Phase 1 — Setup inspection via Swift SDK

Чеклист:

- [x] Ввести typed config model для local/remote entries.
- [x] Обновить parser и validator для `command XOR url`, optional `env` и optional `headers`.
- [x] Заменить full shell environment harvesting на executable-only shell lookup.
- [x] Обновить tests для lookup `node`, `npx` и произвольной команды.
- [x] Реализовать local `MCPStdioProcess` и stdio bridge к Swift SDK.
- [x] Подключить SDK `HTTPClientTransport` с literal headers.
- [x] Реализовать OAuth authorization coordinator:
  - in-memory token storage;
  - explicit `Sign in`;
  - loopback callback;
  - sign-out cleanup.
- [x] Реализовать `MCPServerSession`:
  - владеет `Client` и transport;
  - local session также владеет `Process`;
  - хранит initialize result;
  - загружает tools snapshot;
  - корректно disconnects/tears down.
- [x] Ввести UI row status model:
  - `ready`;
  - `failed(AppError)`;
  - `loading`.
- [x] Сверстать compact MCP server row:
  - status glyph и server name слева;
  - error `HelpButton` с `questionmark.circle` и server toggle справа;
  - transport address не отображается;
  - error popover показывает `AppError.summary` и `recovery`.
  - текущий static UI mock берёт ready, error и loading rows из `MCPServerRowMocks`.
- [ ] Подключить server-level toggle:
  - preference хранится отдельно от `mcp.json` по stable `serverName`;
  - новая server entry по умолчанию включена;
  - enabled server запускает inspection session;
  - disabled server disconnects session.
- [ ] Реализовать `MCPServersClient` facade для parse/validate/connect/list-tools flow.
- [ ] Подключить server snapshots к `ToolsSettingsFeature`:
  - перенести mock snapshots в mock/preview implementation `MCPServersClient`;
  - live MCP-вкладка получает rows только через `MCPServersClient`;
  - передавать server name, status и enabled state из snapshot.
- [ ] Расширить MCP-вкладку server inspection:
  - сделать server row expandable;
  - в этом же инкременте перенести status вправо в `[?] [status] [toggle]`;
  - server name;
  - ready/error/loading status glyph;
  - tools count;
  - expandable tool names;
  - `Sign in` / `Sign out` для OAuth remote entry.

Границы Phase 1:

- tool execution не подключается;
- keep-alive/restart/backoff manager не добавляется;
- individual tool enable toggles не добавляются;
- OAuth tokens не персистятся;
- MCP tools не включаются в inference/tool loop.

### Phase 2 — User-facing enable/disable controls

Цель фазы:
- дать пользователю управление individual tools внутри enabled server.

Принципы:
- `mcp.json` остаётся source of truth только для server definitions;
- user preferences живут отдельно от `mcp.json`;
- effective tool set вычисляется как `server.enabled && tool.enabled`.

Чеклист:
- [ ] Ввести persistence для MCP user preferences отдельно от `mcp.json`:
  - tool enabled flags.
- [ ] Зафиксировать stable keys:
  - `serverName` из `mcpServers`;
  - `toolName` из `tools/list`.
- [ ] Добавить state/models для preferences:
  - `MCPToolPreference`.
- [ ] Обновить `MCPServersClient`/session snapshots:
  - считать effective enabled state для server/tool rows.
- [ ] Расширить MCP-вкладку:
  - per-tool toggles внутри disclosure;
  - summary вида `3 tools enabled of 5`.
- [ ] Зафиксировать default policy:
  - новые tools по умолчанию включены, если server включён.
- [ ] Сохранить общий tool catalog отключённым до Phase 3.

### Phase 3 — Runtime integration into app tool system

Цель фазы:
- превратить discovered MCP tools в реальные user-facing tools приложения.

Чеклист:
- [ ] Определить runtime model для effective MCP tools:
  - только enabled servers;
  - только enabled tools.
- [ ] Связать `MCPServersClient` с общим tool catalog/runtime.
- [ ] Сохранить merge/conflict resolution по runtime tool name.
- [ ] Добавить execution path:
  - `tools/call` через активную `MCPServerSession`;
  - typed mapping результата в общий app tool outcome.
- [ ] Добавить error surfacing через `AppError`:
  - server disconnected;
  - authorization required;
  - initialize failed;
  - tools/list failed;
  - tools/call failed.
- [ ] Добавить focused tests:
  - local/remote config parsing;
  - command resolution;
  - stdio session boot;
  - HTTP session boot;
  - OAuth state flow;
  - tools listing;
  - enable/disable filtering;
  - runtime tool call path.

### Phase 4 — Optional lifecycle hardening

Phase 4 начинается после working Phase 3 и отдельного согласования.

Чеклист:
- [ ] Решить keep-alive или on-demand session policy.
- [ ] Решить restart/backoff policy.
- [ ] Добавить richer readiness diagnostics.
- [ ] Рассмотреть поддержку `resources` и `prompts`.
- [ ] Отдельно решить sampling/roots/elicitation capabilities.

## Phase 1 concrete UI contract

`Reload`:

- перечитывает `mcp.json`;
- выполняет config validation;
- независимо создаёт local/remote server inspection sessions;
- выполняет `initialize` и `tools/list` там, где connection/auth state это позволяет;
- не открывает OAuth browser автоматически.

Текущий static UI increment:

- rows берутся из `MCPServerRowMocks`;
- status glyph и server name находятся слева;
- error `HelpButton` и server toggle находятся справа;
- transport address не отображается;

Expandable snapshot increment:

- live rows берутся из `MCPServersClient` snapshots;
- static mocks переезжают в mock/preview implementation `MCPServersClient`;
- production implementation отдаёт реальные server snapshots;
- server name остаётся слева;
- error `HelpButton`, status glyph и server toggle формируют правый блок `[?] [status] [toggle]`;
- tools count;
- expandable tool names;
- user-triggered OAuth actions.

Failure конкретной server entry отображается в её row. Остальные entries продолжают загружаться независимо. Config validation errors и runtime session failures остаются разными типами состояния; HTTP auth classification остаётся ответственностью Swift SDK.

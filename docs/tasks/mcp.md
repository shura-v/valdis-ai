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

### App-level web authentication boundary

`WebAuthenticationClient` является общей app-level инфраструктурой для browser-based authorization:

- принимает authorization URL и ожидаемый HTTPS callback;
- запускает platform `ASWebAuthenticationSession`;
- возвращает callback URL инициировавшему consumer;
- владеет presentation, activation, cancellation и platform lifecycle;
- не парсит OAuth code/state и не владеет discovery, scopes, token exchange или token storage.

Первый consumer — macOS MCP authorization. Будущие iOS MCP и provider authorization flows используют тот же client, сохраняя собственную protocol/business logic в своих coordinators или SDK.

Общий callback contract:

- callback URL: `https://valdis.app/oauth/callback`;
- Apple implementation использует `ASWebAuthenticationSession.Callback.https` и Associated Domains `webcredentials`;
- глобальный Universal Link router через `onOpenURL` для authorization не добавляется;
- текущий implementation increment добавляет только macOS adapter;
- iOS adapter остаётся отдельным будущим platform increment.

### MCP authorization boundary

Целевая граница ответственности:

- MCP server публикует OAuth requirements через HTTP challenge и discovery metadata.
- Swift SDK выполняет Protected Resource Metadata discovery, Authorization Server/OIDC discovery, PKCE, CIMD/Dynamic Client Registration, token exchange, refresh и retry.
- `MCPAuthorizationCoordinator` передаёт browser presentation общему `WebAuthenticationClient` и отображает MCP authorization state.
- OAuth client ID — hosted metadata document `https://valdis.app/oauth/client-metadata.json`.
- MCP metadata регистрирует общий app-level redirect `https://valdis.app/oauth/callback`.

Текущий loopback coordinator остаётся изолированной инфраструктурой и не подключается к `MCPServersClient`. End-to-end OAuth включается только после одновременной публикации metadata document, HTTPS callback и app-side callback adapter.

MCP platform contract:

- Каждая платформа завершает OAuth только для MCP session, которой владеет локально.
- macOS MCP runtime использует этот callback для своих remote MCP servers.
- Будущий iOS MCP runtime использует тот же callback только при работе с локальной iOS model/runtime.
- Когда iOS использует server runtime, server-side MCP остаётся чёрным ящиком; client видит только общий `Use server tools` intent и не управляет server MCP config/status/auth.

Interactive flow:

1. Background reload/connect может использовать уже существующий in-memory token.
2. Background reload/connect не открывает browser автоматически.
3. Browser открывается только после пользовательского `Sign in`.
4. `MCPAuthorizationCoordinator` вызывает общий `WebAuthenticationClient`.
5. Platform adapter возвращает callback URL в `OAuthAuthorizationDelegate` на том же устройстве.
6. SDK завершает code exchange и повторяет MCP request.
7. После успешной авторизации session выполняет `initialize` и `tools/list`.
8. Reload неизменённой signed-in entry сохраняет SDK session вместе с registration metadata и повторяет `tools/list`.

Token policy Phase 1:

- используется SDK `InMemoryTokenStorage`;
- access/refresh tokens не записываются в `mcp.json`;
- Keychain не используется;
- перезапуск приложения требует повторной авторизации;
- `Disconnect` закрывает session;
- `Sign out` очищает in-memory OAuth state.

Valdis не дублирует HTTP challenge/retry state Swift SDK. Terminal authorization errors, которые SDK возвращает как общий `MCPError`, остаются session failures. Ручные OAuth endpoint overrides и pre-registered confidential client secrets не входят в Phase 1.

### Per-server operation ownership

До подключения end-to-end OAuth вводится единый lifecycle owner для каждой server entry:

- `MCPServersRuntime` читает config, reconciles server runtimes и агрегирует snapshots;
- отдельный `MCPServerRuntime` владеет config, authorization coordinator, session, snapshot и текущей операцией одного server;
- для одного server одновременно выполняется только одна операция: inspection, `Sign in`, `Sign out` или disconnect;
- новая операция завершает cleanup предыдущей до начала работы с тем же server;
- другие servers продолжают inspection и authorization независимо;
- операция создаёт и очищает собственные временные coordinator/authorizer/session resources;
- authorization state и session публикуются атомарно только владельцем завершившейся операции;
- background inspection не создаёт interactive authorizer и не запускает Dynamic Client Registration;
- одна session не выполняет несколько `tools/list` refresh одновременно.

## Layer boundaries

### App infrastructure layer

- `WebAuthenticationClient` является общей boundary для browser presentation и HTTPS callback.
- macOS и iOS предоставляют собственные platform adapters с одинаковым контрактом.
- OAuth consumers самостоятельно владеют client registration, scopes, state verification, token exchange и storage.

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
- `MCPAuthorizationCoordinator` связывает Swift SDK с общим `WebAuthenticationClient` и MCP authorization state.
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
- [x] Реализовать OAuth authorization coordinator infrastructure:
  - in-memory token storage;
  - explicit `Sign in`;
  - временный macOS loopback callback;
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
  - preview client предоставляет ready, error и loading snapshots.
- [x] Реализовать `MCPServersClient` facade для parse/validate/connect/list-tools flow.
- [x] Подключить server snapshots к `ToolsSettingsFeature`:
  - перенести mock snapshots в mock/preview implementation `MCPServersClient`;
  - live MCP-вкладка получает rows только через `MCPServersClient`;
  - передавать server name, status и enabled state из snapshot.
- [ ] Ввести per-server operation ownership до подключения OAuth:
  - `MCPServersRuntime` остаётся config/snapshot aggregator;
  - отдельный `MCPServerRuntime` сериализует inspection, `Sign in`, `Sign out` и disconnect одного server;
  - временные resources принадлежат создавшей их операции и очищаются до следующей операции;
  - authorization state и session публикуются одним atomic commit после проверки ownership;
  - operations разных servers выполняются независимо;
  - добавить focused regression tests на replacement, cancellation, teardown и независимость servers.
- [ ] Опубликовать prerequisites общего app-level HTTPS callback в `valdis-site`:
  - hosted MCP client metadata разрешает `https://valdis.app/oauth/callback`;
  - `/.well-known/apple-app-site-association` содержит `webcredentials` для app identifier;
  - оба URL опубликованы и возвращают `200` до включения client ID в shipping app.
- [ ] Реализовать общий `WebAuthenticationClient` с macOS live adapter:
  - добавить macOS Associated Domains entitlement `webcredentials:valdis.app`;
  - реализовать `ASWebAuthenticationSession.Callback.https` presentation и callback;
  - поддержать controlled cancellation и `AppError` boundary;
  - не добавлять OAuth discovery/token logic в общий client;
  - не добавлять iOS adapter в этот increment.
- [ ] Подключить macOS MCP OAuth к общему `WebAuthenticationClient`:
  - заменить временный loopback listener;
  - подключить `MCPAuthorizationCoordinator` к per-server runtime и remote `MCPServerSession`;
  - отражать generic authorization state в server snapshot без привязки к конкретному endpoint;
  - добавить facade actions `signIn(serverName)` и `signOut(serverName)`;
  - background reload не создаёт interactive authorizer, не запускает DCR и не открывает browser;
  - `Sign in` запускается только пользователем и после OAuth выполняет `initialize` и `tools/list`;
  - сохранить explicit `Sign in`, cancellation и sign-out cleanup;
  - `Sign out` очищает in-memory tokens, disconnects session и возвращает `signInRequired`;
  - literal `Authorization` продолжает работать без автоматического OAuth flow;
  - оставить MCP discovery, PKCE, CIMD/DCR, exchange и refresh во Swift SDK.
- [ ] Подключить server-level toggle:
  - preference хранится отдельно от `mcp.json` по stable `serverName`;
  - новая server entry по умолчанию включена;
  - enabled server запускает inspection session;
  - disabled server disconnects session.
- [ ] Расширить MCP-вкладку server inspection:
  - сделать server row expandable;
  - в этом же инкременте перенести status вправо в `[?] [status] [toggle]`;
  - server name;
  - ready/error/loading status glyph;
  - tools count;
  - expandable tool names.

Границы Phase 1:

- tool execution не подключается;
- keep-alive/restart/backoff manager не добавляется;
- individual tool enable toggles не добавляются;
- OAuth tokens не персистятся;
- MCP tools не включаются в inference/tool loop.

Будущий iOS platform increment:

- добавляет iOS Associated Domains entitlement и live adapter общего `WebAuthenticationClient`;
- использует тот же HTTPS callback для локальных iOS authorization consumers;
- подключается только к MCP sessions локального iOS runtime;
- не раскрывает и не проксирует MCP servers, config, status или OAuth server runtime.

Будущий provider authorization consumer:

- использует общий `WebAuthenticationClient` только для browser/callback lifecycle;
- сохраняет provider-specific client ID, scopes, code/state validation, token exchange и storage в provider boundary;
- не зависит от MCP client metadata или MCP SDK.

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
- сразу публикует все server rows в `loading` и обновляет каждую по мере готовности;
- выполняет `initialize` и `tools/list` там, где connection/auth state это позволяет;
- не открывает OAuth browser автоматически.

Текущий compact UI increment:

- live rows берутся из `MCPServersClient` snapshots;
- preview rows берутся из preview implementation `MCPServersClient`;
- status glyph и server name находятся слева;
- error `HelpButton` и server toggle находятся справа;
- transport address не отображается;

Expandable snapshot increment:

- server name остаётся слева;
- error `HelpButton`, status glyph и server toggle формируют правый блок `[?] [status] [toggle]`;
- tools count;
- expandable tool names;
- user-triggered OAuth actions.

Failure конкретной server entry отображается в её row. Остальные entries продолжают загружаться независимо. Config validation errors и runtime session failures остаются разными типами состояния; HTTP auth classification остаётся ответственностью Swift SDK.

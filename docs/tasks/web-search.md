# Web Search tool

Статус: активная задача.

## Scope and intent

- Добавить `Web Search` как отдельную секцию в `Tools`, не внутри `Local tools`.
- Первый инкремент: только built-in network-backed search через:
  - Brave Search API;
  - SearXNG HTTP endpoint.
- Не добавлять local/npx/Docker flow для Web Search.
- Не использовать MCP SDK для built-in Web Search.
- Brave MCP server остаётся обычным generic MCP-сценарием, не special case этой задачи.

## Product shape

`Tools` должен показывать:

- top-level `Use tools` как общий gate для всего tool runtime;
- `Local tools` для device-local tools (`current_date_time`, `nearby_places`);
- отдельную секцию `Web Search`;
- `Use server tools` в текущем server-runtime-only смысле.

`Web Search` UI:

- provider picker:
  - `Brave Search API`;
  - `SearXNG`;
- Brave:
  - API key;
- SearXNG:
  - Base URL;
  - Auth: `None` or `Bearer token`;
  - token field only for the selected auth mode.

## Architecture

### Settings and secrets

- Не использовать `RoleSelection`.
- Не использовать `ProviderInstance`.
- Web Search provider settings — app-level settings, not capability/provider selection.
- Хранить non-secret settings в defaults:
  - selected provider kind;
  - SearXNG base URL;
  - SearXNG auth mode.
- Хранить secrets только в Keychain через `SecretRepo`.
- Keychain refs не хранить в reducer state и не хардкодить в UI.
- Ввести computed refs, например:
  - `WebSearchKeychainRef.apiKey(for: .brave)`;
  - `WebSearchKeychainRef.searxngBearerToken`.

Secret policy:

- Brave key отправлять как `X-Subscription-Token`.
- SearXNG auth modes:
  - `None`: no auth headers;
  - `Bearer token`: `Authorization: Bearer <token>`.
- Brave без ключа — явный `AppError.provider(.apiKeyMissing)`.
- SearXNG без auth разрешён, если задан Base URL and auth mode is `None`.
- SearXNG `Bearer token` без token — явный `AppError.provider(.apiKeyMissing)`.
- Не делать fallback между Brave и SearXNG.

Recommended Caddy shape for self-hosted SearXNG where normal HTML search stays behind Basic auth and JSON API requests use Bearer:

```caddyfile
searxng.example.com {
    encode zstd gzip

    @json query format=json
    @jsonBearer {
        query format=json
        header Authorization "Bearer {$SEARXNG_BEARER_TOKEN}"
    }

    handle @jsonBearer {
        reverse_proxy 127.0.0.1:8080
    }

    handle @json {
        header WWW-Authenticate "Bearer realm=\"searxng\""
        respond "Unauthorized" 401
    }

    handle {
        basic_auth {
            user {$SEARXNG_BASIC_PASSWORD_HASH}
        }

        reverse_proxy 127.0.0.1:8080
    }
}
```

The app should use the same SearXNG Base URL as the browser UI and call `/search?q=...&format=json` with the Bearer token.

SearXNG must allow JSON responses for tool use. In `settings.yml`:

```yaml
search:
  formats:
    - html
    - json
```

### Runtime

- Добавить `WebSearchClient` dependency.
- Live client dispatches by selected provider:
  - Brave uses fixed Brave Search API endpoint;
  - SearXNG uses configured Base URL and selected auth mode.
- Добавить `WebSearchTool` в общий tool runtime.
- Stable persistence/runtime identity: `web_search`.
- Tool output нормализовать в app model:
  - title;
  - URL;
  - snippet/description;
  - source/date when available.
- Tool participates only when:
  - global `Use tools` is enabled;
  - `web_search` is enabled;
  - selected provider is configured enough to execute.

### Tool advertising contract

- Advertise `web_search` through the existing `ToolDefinitionDTO` snapshot path and `client.tools.updated`; do not add a new transport/event contract.
- Do not store `web_search` in `enabledLocalTools`: that setting remains only for device-local tools (`current_date_time`, `nearby_places`).
- Add a separate persisted user intent for Web Search, e.g. `webSearchEnabled`.
- `Use tools` remains the global gate for all tools.
- The advertised `web_search` definition should use:
  - `id: "web_search"` for persistence;
  - `name: "app_web_search"` for runtime merge/execution;
  - `enabled: useTools && webSearchEnabled && selected provider is configured enough`;
  - `is_device_only: false`.
- `ClientToolCatalogClient.snapshot` / `ClientToolDefinitionCatalog.snapshot` should assemble both local tools and Web Search without changing the transport-level DTO.
- Availability ownership stays inside `WebSearchTool` or a thin availability context/adapter:
  - Brave is available only when the stored Brave API key exists;
  - SearXNG is available when Base URL is non-empty;
  - SearXNG Bearer auth additionally requires the stored bearer token;
  - no fallback between providers.

### LLM-facing tool contract

Native tool/function definition should expose:

- `name`: `app_web_search`;
- `description`: short usage description, e.g. `Searches the web for current or external information and returns normalized search results.`;
- `input_schema`:

```json
{
  "type": "object",
  "properties": {
    "query": {
      "type": "string",
      "description": "Search query to run on the configured web search provider."
    },
    "result_limit": {
      "type": "number",
      "description": "Optional maximum number of results to return. Defaults to 5."
    }
  },
  "required": ["query"],
  "additionalProperties": false
}
```

`system_instruction` should explain when and how to use the tool. Draft:

```text
Use app_web_search when the user asks for current facts, external web information, recent events, prices, schedules, product availability, or source-backed lookup. Do not use it for local app state, private user data, or ordinary conversation. Write search queries in the language most likely to find authoritative results. After using app_web_search, answer from the returned results and do not invent details not present in them.
```

Tool result output should have a stable JSON shape:

```json
{
  "status": "ok | no_results | error",
  "query": "string",
  "results": [
    {
      "title": "string",
      "url": "string",
      "snippet": "string",
      "source": "string",
      "date": "string"
    }
  ],
  "error": {
    "code": "string",
    "message": "string"
  }
}
```

Rules:

- `results` is present for `ok` and `no_results`; for `no_results` it is an empty array.
- `error` is present only for `error`.
- Optional provider fields (`source`, `date`) should be omitted when unavailable rather than filled with placeholder values.
- Recoverable tool failures return `status: "error"` plus the `AppError` stable code and user-facing message.
- Fatal failures still use the runtime `.failure(AppError)` path.

## Implementation plan

### Phase 1 — Settings and UI

- [x] Добавить `WebSearchProviderKind`.
- [x] Добавить `WebSearchSettings` and defaults key.
- [x] Добавить `WebSearchKeychainRef` with computed refs.
- [x] Расширить secrets dependency для set/delete/hasSecret, чтобы feature не дергала `SecretRepo.shared` напрямую.
- [x] Расширить `ToolsSettingsFeature` state/actions:
  - selected provider;
  - SearXNG Base URL;
  - SearXNG auth mode;
  - transient API key field state;
  - `hasStoredSecret` flags;
  - save/clear secret actions.
- [x] Добавить отдельную `Web Search` секцию в `ToolsSetupView`.
- [x] Не менять смысл `Use server tools`.

### Phase 2 — Search client

- [x] Добавить request/result models for normalized web search.
- [x] Реализовать Brave client:
  - fixed endpoint;
  - `X-Subscription-Token`;
  - response mapping into normalized results.
- [x] Реализовать SearXNG client:
  - configured Base URL;
  - optional Bearer auth;
  - response mapping into normalized results.
- [x] Map all failures to `AppError`.

### Phase 2.5 — Settings test action

- [x] Добавить кнопку `Test` в `Web Search` setup UI справа от `Clear`.
- [x] Enable `Test` only when the selected provider has the minimum required fields:
  - Brave Search API: stored or draft API key;
  - SearXNG: non-empty Base URL.
- [x] Test action should call the selected provider through `WebSearchClient` with a small fixed query and show success/failure in the setup section.
- [x] For SearXNG with `Bearer token` auth, require stored or draft token before enabling the test action.

### Phase 3 — Tool definition and persisted intent

- [x] Добавить separate persisted user intent for Web Search (`webSearchEnabled` or equivalent), не используя `enabledLocalTools`.
- [x] Добавить `WebSearchTool` definition with stable `id: "web_search"` and runtime `name: "app_web_search"`.
- [x] Добавить LLM-facing description, input schema, and system instruction.
- [x] Зафиксировать stable tool output JSON contract (`ok` / `no_results` / `error`) near the tool boundary.

### Phase 4 — Catalog, availability, and advertising

- [x] Подключить `web_search` в shared/client tool catalog without changing transport DTOs.
- [x] Advertise `web_search` через existing `ToolDefinitionDTO` snapshot / `client.tools.updated` path.
- [x] Добавить availability check based on selected provider configuration:
  - Brave requires stored API key;
  - SearXNG requires non-empty Base URL;
  - SearXNG Bearer auth additionally requires stored bearer token.
- [x] Ensure advertised `enabled` is `useTools && webSearchEnabled && selected provider is configured enough`.
- [x] Ensure Web Search does not participate in `enabledLocalTools` and is not shown as a device-local tool.

### Phase 5 — Live execution and runtime semantics

- [x] Подключить live execution через `WebSearchClient`.
- [x] Map successful results and empty result sets to stable tool JSON (`ok` / `no_results`).
- [x] Map recoverable tool failures to `status: "error"` with stable `AppError` code and user-facing message.
- [x] Keep fatal runtime failures on the existing `.failure(AppError)` path.
- [x] Preserve existing skip/cancel semantics through the normal tool runtime path.

### Phase 6 — End-to-end tool loop

- [ ] Ensure provider `toolCall` for `web_search` is executed by runtime, appended back, and the same response continues/completes.
- [ ] Ensure no host-side surrogate execution is introduced for client-advertised tools.

### Phase 6.5 — Tool execution visibility

- [x] Show active tool display names in the chat status indicator alongside the generic thinking text while a tool is executing.
- [x] Keep used tool names visible for the current inference and clear them when the inference reaches a terminal state.
- [x] Publish local host tool execution status through the shared `ToolExecutionStatusTracker`.

### Phase 7 — Tests

- [x] `ToolsSettingsFeature`: provider/base URL persistence.
- [x] `ToolsSettingsFeature`: set/delete/hasSecret flows.
- [x] `WebSearchClient`: Brave request uses fixed endpoint and `X-Subscription-Token`.
- [x] `WebSearchClient`: SearXNG request uses configured Base URL.
- [x] `WebSearchClient`: SearXNG Bearer header appears only when key exists.
- [x] `WebSearchClient`: missing Brave key maps to `AppError.provider(.apiKeyMissing)`.
- [x] `WebSearchClient`: missing SearXNG selected-auth secret maps to `AppError.provider(.apiKeyMissing)`.
- [x] Phase 3: `WebSearchTool` definition/schema/system instruction wiring.
- [x] Phase 4: `WebSearchTool` advertised only when `Use tools`, Web Search intent, and provider configuration allow it.
- [x] Phase 4: Web Search remains separate from `enabledLocalTools` / device-local tools.
- [x] Phase 5: output contract maps results, empty results, and recoverable errors.
- [x] Phase 5: live dispatch through `ToolExecutorClient`.
- [x] Phase 6.5: active local tool execution status exposes tool display name and clears after completion.
- [ ] End-to-end tool-loop test: provider emits `web_search`, runtime executes, appends result, response completes.

## Acceptance

- `Web Search` is visible as its own section in `Tools`.
- `Local tools` remains device-local only.
- `Use server tools` remains server-runtime-only.
- Brave key is stored only in Keychain and is never persisted in defaults.
- SearXNG Bearer token is stored only in Keychain when provided.
- Missing/misconfigured provider state is explicit, with `AppError`, and never silently falls back to another provider.
- `web_search` executes through the existing V2 tool runtime path.

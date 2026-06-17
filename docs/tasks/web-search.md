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

- [ ] Добавить кнопку `Test` в `Web Search` setup UI справа от `Clear`.
- [ ] Enable `Test` only when the selected provider has the minimum required fields:
  - Brave Search API: stored or draft API key;
  - SearXNG: non-empty Base URL.
- [ ] Test action should call the selected provider through `WebSearchClient` with a small fixed query and show success/failure in the setup section.
- [ ] For SearXNG with `Bearer token` auth, require stored or draft token before enabling the test action.

### Phase 3 — Tool runtime

- [ ] Добавить `WebSearchTool`.
- [ ] Подключить tool в `ClientToolRegistry`.
- [ ] Добавить availability check based on selected provider configuration.
- [ ] Подключить live execution через `WebSearchClient`.
- [ ] Preserve existing skip/cancel semantics through the normal tool runtime path.

### Phase 4 — Tests

- [ ] `ToolsSettingsFeature`: provider/base URL persistence.
- [ ] `ToolsSettingsFeature`: set/delete/hasSecret flows.
- [x] `WebSearchClient`: Brave request uses fixed endpoint and `X-Subscription-Token`.
- [x] `WebSearchClient`: SearXNG request uses configured Base URL.
- [x] `WebSearchClient`: SearXNG Bearer header appears only when key exists.
- [x] `WebSearchClient`: missing Brave key maps to `AppError.provider(.apiKeyMissing)`.
- [x] `WebSearchClient`: missing SearXNG selected-auth secret maps to `AppError.provider(.apiKeyMissing)`.
- [ ] `WebSearchTool`: catalog/schema wiring.
- [ ] `WebSearchTool`: live dispatch through `ToolExecutorClient`.
- [ ] End-to-end tool-loop test: provider emits `web_search`, runtime executes, appends result, response completes.

## Acceptance

- `Web Search` is visible as its own section in `Tools`.
- `Local tools` remains device-local only.
- `Use server tools` remains server-runtime-only.
- Brave key is stored only in Keychain and is never persisted in defaults.
- SearXNG Bearer token is stored only in Keychain when provided.
- Missing/misconfigured provider state is explicit, with `AppError`, and never silently falls back to another provider.
- `web_search` executes through the existing V2 tool runtime path.

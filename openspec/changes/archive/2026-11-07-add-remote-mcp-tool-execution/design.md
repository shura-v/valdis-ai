## Context

See proposal.md for motivation and specs for required behavior. Current state that shapes the approach:

- `MCPToolSourceClient` (`reconcileAuthorization`, `inspect`, `signIn`, `signOut`) over `MCPToolSourceRuntime` already performs operation-scoped inspection with `MCPToolSourceOperation` and keeps one `MCPAuthorizationContext` per source in `MCPAuthorizationRegistry`.
- Source rows, `inspectionID` stale-result checks, and inspection effects live in `ToolsSettingsFeature`. Runtime selection reaches the reducer only from `ToolsSetupView` (`.llm` provider kind `.serverBacked` → `.server`), so nothing runs unless the screen is open.
- `MCPAuthorizationTokenStorage` wraps the SDK `InMemoryTokenStorage`. The SDK `TokenStorage` protocol is synchronous (`save`, `load`, `clear`). `OAuthAccessToken` is `Codable` and carries `refreshToken` and the DCR-assigned `clientID`. `makeAuthorizer` always starts from `.none(clientID: "")`.
- Tool pipeline: `LocalMessageFacet.runtimeToolCatalog(for:)` builds the per-message catalog, and for realtime calls `ClientHub.mergeToolCatalog(... mcpTools: [])`, which already reserves an MCP slot after client and server-local tools. `ToolExecutorClient+Live` resolves names only through `ClientToolRegistry`, and `InferenceRunner+ToolLoop` calls `toolExecutor.execute`.
- `SecretsClient`/`SecretRepo` provide Keychain access; `SecretRepo` is synchronous.

## Goals / Non-Goals

**Goals:**
- One local-runtime owner of MCP source state, shared by Tools setup and inference.
- Keep every MCP network operation operation-scoped, including `tools/call`.
- Reuse the existing source client, authorization registry, and tool merge points instead of adding parallel paths.

**Non-Goals:**
- Long-lived MCP sessions, reconnect logic, or `notifications/tools/list_changed` handling.
- Streaming or progress notifications for tool calls.
- Cleanup of Keychain entries for sources removed while the app was not running.

## Decisions

### 1. A Core actor owns source rows: `MCPToolCatalog`
Add `actor MCPToolCatalog` in `Valdis/Core/Infrastructure/MCP/` with a TCA dependency facade `MCPToolCatalogClient`: `rows()` stream, `reload()`, `setEnabled(serverName:_:)`, `signIn(serverName:)`, `signOut(serverName:)`, `setRuntimeSelection(_:)`, `advertisedTools() -> [ToolDefinitionDTO]`, and `call(_ request: ToolExecutionRequest) -> ToolExecutionOutcome`. It moves the row logic out of `ToolsSettingsFeature` unchanged in substance: one row per descriptor, a fresh row-owned `inspectionID` per started inspection, and results accepted only on a `serverName` + `inspectionID` match. Rows are published as immutable snapshots.

- `ToolsSettingsFeature` observes `rows()` and sends commands. It keeps only presentation state (expanded rows, the config-file URL for Edit).
- A composition-level driver, following `ClientToolsAdvertisedSnapshotDriver`, starts the catalog at launch and pushes runtime selection from the `.llm` selection (`.serverBacked` → `.server`). `ToolsSetupView` stops being the source of runtime selection.
- After each row change the catalog calls `clientToolCatalogInvalidation.invalidate()`, so stateful sessions and connected clients pick up a new catalog through the existing path.

Alternative considered: inspect all enabled sources at the start of every message. Rejected by the user: it adds `initialize` + `tools/list` latency to every response and stalls on an unreachable server. Held rows are state produced by the latest inspection, not a cache: Reload still always reinspects.

### 2. Enabled preference in `UserDefaults`
Store the disabled server names in `UserDefaults` as `[String]` under a new defaults key `mcpDisabledServers`. A missing name means enabled, which gives the default-on behavior without writing an entry for each new source. The catalog keeps the `disabled` state as a row and does not inspect such sources. Runtime switching never writes this key.

### 3. Advertised names: `<serverName>__<toolName>`
The catalog builds `ToolDefinitionDTO` from `Tool` (`name`, `description`, `inputSchema` → `input_schema`), with `is_device_only = false`, `enabled = true`, and the existing default execution policy. It validates `^[A-Za-z0-9_-]{1,64}$` and uniqueness against MCP names and the local tool names it receives. Rejected tools stay in the row with a reason (`invalidName`, `nameConflict`) for the expanded list. Each advertised name maps to `(serverName, toolName)` inside the catalog, so execution never parses the prefixed name.

Alternatives considered: unprefixed names (frequent collisions between servers), and hashing long names (unreadable for the model and the user).

### 4. Execution routes through `ToolExecutorClient`
`ToolExecutorClient.live` first checks `ClientToolRegistry`. An unknown name goes to `MCPToolCatalogClient.call`, and only if the catalog does not know the name either does it return the existing `.inference(.toolExecutionUnknown)`. `InferenceRunner+ToolLoop` stays unchanged.

`MCPToolSourceOperation` gets `call(descriptor, toolName, arguments, authorizer)`: build transport, `initialize`, `callTool`, disconnect in every exit path, like `inspect`. `MCPToolSourceRuntime` runs it through the source's existing context with `interaction: .nonInteractive`. `authorizationRequired` becomes `AppError` `.mcp(.authorizationRequired)`, and the catalog moves that row to `notAuthorized`. `JSONValue` arguments convert to `[String: Value]`; a non-object argument payload fails with `.mcp(.toolArgumentsInvalid)`.

Result mapping: text items are joined into the output text; image, audio, and resource items become `{type, mimeType}` entries. `isError == true` → `.recoverable(result, AppError(.mcp(.toolCallReturnedError)))`; transport or protocol failures → `.failure(AppError(.mcp(.toolCallFailed)))`. Each error carries `server` and `tool` details.

### 5. Realtime: fill the existing `mcpTools` slot
`LocalMessageFacet.runtimeToolCatalog(for:)` appends `advertisedTools()` for `.ui` requests and passes them as `mcpTools:` for `.realtime` requests. The merge only happens when `request.useServerTools` is set, which matches the server-local tool rule. Client-wins conflict handling already exists in `mergeToolCatalog`. Calls arrive at the host's `ToolExecutorClient`, so no realtime protocol change is needed.

### 6. Keychain-backed `TokenStorage`
Replace `MCPAuthorizationTokenStorage`'s in-memory backing with a Keychain-backed one. It is still a `final class ... TokenStorage, @unchecked Sendable` guarded by `NSLock`, and it encodes `OAuthAccessToken` as JSON through `SecretRepo`, which matches the synchronous SDK protocol. The Keychain reference is `mcp.oauth.<serverName>.<sha256 of the authorization-relevant definition>`, so a changed URL never reuses old credentials.

- `MCPAuthorizationRegistry.existingContext(for:)` also creates a context when Keychain credentials exist for the key. `makeAuthorizer` seeds `.none(clientID: storedToken.clientID ?? "")`, so refresh and reauthorization use the DCR client.
- `invalidate()` (Sign out, reconcile on removal or definition change) deletes the Keychain item and keeps blocking late SDK writes.
- Keychain read/write failures are logged and treated as missing credentials; the next inspection then reports `authorizationRequired` explicitly.

Alternative considered: persisting through async `SecretsClient` inside `MCPAuthorizationContext`. Rejected because the SDK writes tokens synchronously during refresh, so an async boundary would lose or reorder writes.

### 7. Remove stdio
Delete `MCPStdioProcess.swift`, `DefaultExecutableLocator.swift`, `ShellExecutableLocator.swift`, `MCPLocalServerConfig`, and `MCPServerConfig.local`. `MCPServerConfig` is removed; `MCPConfig.servers` and `MCPToolSourceDescriptor.config` use `MCPRemoteServerConfig` directly. `MCPToolSourceConnection` drops its process-termination hook. `MCPConfigValidator` reports an entry with `command` as a new `.mcp(.commandNotSupported)` with `path` and `server` details, so the summary names the actual problem. Remove the AppError codes used only by stdio (`stdioUnsupportedPlatform`, `shellUnavailable`, `executableLookup*`, `executableNotFound`, `processLaunchFailed`, `conflictingTransports`, `invalidCommandValue`, `invalidArgsValue`, `invalidEnvValue`) and their summary/recovery mappings. `unsupportedPlatform` stays: `MCPConfigFileClient` still uses it.

New MCP codes for this change: `authorizationRequired`, `toolUnavailable` (source disabled, removed, or not ready at call time), `toolArgumentsInvalid`, `toolCallReturnedError`, `toolCallFailed`. Each gets summary and recovery text.

## Risks / Trade-offs

- [Catalog rows can be stale between Reloads, for example when a server adds tools] → Reload, Sign in, enable, and runtime return all reinspect; `list_changed` is out of scope.
- [A tool that exists in an advertised snapshot can disappear from the server before the call] → the server error is mapped to `.mcp(.toolCallFailed)` and goes back to the model as a failed tool call; no retry.
- [Orphan Keychain items for sources deleted while the app was closed] → the key includes a definition hash, so they are never applied to another source; cleanup is a non-goal.
- [Per-call `initialize` adds latency to every MCP tool call] → accepted for this change; long-lived sessions would need an explicit lifecycle decision.
- [Moving rows into Core rewrites `ToolsSettingsFeatureTests`] → the stale-result and runtime-switch tests move to catalog tests; reducer tests cover only command forwarding and presentation.

## Migration Plan

No data migration: stdio and MCP tool execution are unreleased, and existing in-memory tokens are lost on relaunch anyway. Rollback is a branch revert.

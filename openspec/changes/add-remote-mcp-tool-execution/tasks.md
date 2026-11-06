## 1. Remove stdio sources

- [x] 1.1 Delete `MCPStdioProcess.swift`, `DefaultExecutableLocator.swift`, `ShellExecutableLocator.swift`, `MCPStdioProcessTests.swift`, `ShellExecutableLocatorTests.swift`, and `MCPLocalServerConfig`. Collapse `MCPServerConfig` to the remote definition and drop the `.local` branches in `MCPToolSourceOperation` and `MCPToolSourceRuntime`. Verify: `rg "MCPStdioProcess|ExecutableLocator|MCPLocalServerConfig|stdioUnsupportedPlatform" Valdis ValdisTests` returns nothing.
- [x] 1.2 Make `MCPConfigValidator` reject a `command` entry with `.mcp(.commandNotSupported)`, and remove the stdio-only AppError codes and their summary/recovery mappings. Verify with an updated `MCPConfigParserTests` case for a `command` entry.

## 2. Persist source credentials in the Keychain

- [x] 2.1 Back `MCPAuthorizationTokenStorage` with the Keychain: JSON-encoded `OAuthAccessToken` under `mcp.oauth.<serverName>.<sha256 of authorization-relevant definition>`, with `invalidate()` deleting the item and blocking late writes. Verify with a test: save → new storage instance loads the same token → invalidate → load returns `nil`.
- [x] 2.2 Let `MCPAuthorizationRegistry.existingContext(for:)` restore a context from stored credentials and seed `makeAuthorizer` with the stored `clientID`. Make Sign out and reconcile delete the stored credentials. Verify in `MCPAuthorizationTests`: restore after a new registry, sign-out deletion, and deletion on definition change.

## 3. Add the Core MCP tool catalog

- [x] 3.1 Add `MCPToolCatalog` and `MCPToolCatalogClient` (`rows`, `reload`, `setEnabled`, `signIn`, `signOut`, `setRuntimeSelection`, `advertisedTools`, `call`) with live, `.noop`, and test implementations. Move the row, `inspectionID`, stale-result, and reconcile logic out of `ToolsSettingsFeature`. Verify by moving the progressive-result, stale-result, config-error, and runtime-switch tests from `ToolsSettingsFeatureTests` into new `MCPToolCatalogTests`.
- [x] 3.2 Add the `mcpDisabledServers` defaults key and the `disabled` row state: no inspection while disabled, fresh inspection on enable, authorization kept. Verify with catalog tests for default-on, disable, enable, and state after relaunch.
- [ ] 3.3 Build advertised `ToolDefinitionDTO`s as `<serverName>__<toolName>` with `^[A-Za-z0-9_-]{1,64}$` and uniqueness validation, keeping rejected tools in the row with `invalidName` or `nameConflict`. Call `clientToolCatalogInvalidation.invalidate()` after row changes. Verify with catalog tests for valid, too-long, invalid-character, and conflicting names.
- [ ] 3.4 Add the launch driver that starts the catalog and pushes runtime selection from the `.llm` provider kind (`.serverBacked` → `.server`). Verify with a test that a server-backed selection cancels inspections without reconciling authorization, and that returning to local reloads.

## 4. Execute MCP tools

- [ ] 4.1 Add `MCPToolSourceOperation.call` (initialize → `callTool` → disconnect on every exit) and a non-interactive runtime `call` through the source context. Map `authorizationRequired` to `.mcp(.authorizationRequired)` and the row to `notAuthorized`. Verify with operation tests for success, cleanup on failure and cancellation, and authorization-required.
- [ ] 4.2 Map call results: joined text, `{type, mimeType}` for non-text content, `isError` → `.recoverable` with `.mcp(.toolCallReturnedError)`, other failures → `.mcp(.toolCallFailed)` / `.mcp(.toolUnavailable)` / `.mcp(.toolArgumentsInvalid)`, each with `server`/`tool` details. Add summary/recovery text for the new codes. Verify with catalog `call` tests for each outcome.
- [ ] 4.3 Route unknown names in `ToolExecutorClient+Live` to `MCPToolCatalogClient.call` before returning `.inference(.toolExecutionUnknown)`. Verify with a test that an MCP name reaches the catalog and a fully unknown name still returns `toolExecutionUnknown`.
- [ ] 4.4 Append `advertisedTools()` in `LocalMessageFacet.runtimeToolCatalog(for:)` for `.ui` requests and pass it as `mcpTools:` for `.realtime` requests only when `useServerTools` is set. Verify with tests for a UI catalog that includes MCP tools, realtime with and without server tools, and client-wins on a name conflict.

## 5. Update Tools setup

- [ ] 5.1 Make `ToolsSettingsFeature` observe catalog rows and forward Reload, Sign in, Sign out, and toggle commands. Remove its inspection effects and `ToolsSetupView`'s runtime-selection push. Verify with reducer tests for command forwarding and row updates.
- [ ] 5.2 Add the enabled toggle and the expandable tool-name list with unavailable reasons to `MCPServerRowView`, keeping the server-runtime disabled section. Verify visually in the preview client for ready, disabled, notAuthorized, and failed rows.

## 6. Docs and cleanup

- [ ] 6.1 Update the MCP section of `docs/architecture/tools.md` (catalog owner, naming, execution path, Keychain credentials). Verify: `tools.md` has no stdio references.
- [ ] 6.2 Run `openspec validate add-remote-mcp-tool-execution --strict`, then ask the user to run `make test` and a manual check against one public and one OAuth remote server: tools are listed, called from chat, and still signed in after relaunch.

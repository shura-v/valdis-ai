## Why

MCP sources can already be inspected and authorized in Tools setup, but the tools they discover never reach the model: inspection results live only in the settings reducer, the inference tool executor knows only built-in client tools, and OAuth sessions are lost on every relaunch. Local stdio support adds process lifecycle, executable lookup, and platform branching that the feature branch has not shipped and the current configs do not use.

## What Changes

- **BREAKING (unreleased feature branch only):** Remove local stdio MCP support. A `command` entry in `mcp.json` becomes an invalid source definition and Reload reports a config error. Delete the stdio process, executable lookup, and stdio-specific `AppError` codes.
- Add a Core-owned MCP tool catalog for the local runtime. It loads `mcp.json`, runs per-source inspection on launch, Reload, Sign in, runtime return, and enable toggles, and publishes source rows plus advertised tool definitions to both Tools setup and inference.
- Add a per-source enabled toggle stored outside `mcp.json` by `serverName`. New sources default to enabled; a disabled source is not inspected and contributes no tools.
- Show each ready source's discovered tool names in an expandable section of its row.
- Advertise tools from enabled ready sources to the model under the name `<serverName>__<toolName>` and merge them after client and local tools; tools with names that collide or are not valid model tool identifiers are not advertised and are marked in the row.
- Execute an advertised MCP tool through an operation-scoped session: initialize, `tools/call`, close. The call reuses the source's authorization context non-interactively and maps failures to `AppError`. A tool result with `isError` becomes a recoverable tool outcome.
- Offer the host's MCP tools to a connected client that enabled server tools, and execute those calls on the host.
- Persist OAuth access/refresh tokens and the dynamically registered client ID in the Keychain per source, so a relaunched app inspects and calls signed-in sources without a new Sign in. Sign out, source removal, and authorization-relevant definition changes delete the stored credentials.
- `docs/tasks/mcp.md` is removed; this change and `openspec/specs/mcp-tool-sources` replace it.
- Out of scope: per-tool toggles, keep-alive/restart/backoff, long-lived sessions, resources, prompts, sampling, roots, elicitation.

## Capabilities

### New Capabilities

- `mcp-tool-execution`: Defines how tools from enabled MCP sources are named, advertised to inference and connected clients, and executed through operation-scoped `tools/call` sessions with `AppError` mapping.

### Modified Capabilities

- `mcp-tool-sources`: Remove local stdio sources and platform branching; move source state ownership from Tools setup to a Core catalog; add the per-source enabled toggle and expandable tool names; replace in-memory-only authorization retention with Keychain-persisted source credentials.

## Impact

- `Valdis/Core/Infrastructure/MCP/`: delete `MCPStdioProcess.swift`, `DefaultExecutableLocator.swift`, `ShellExecutableLocator.swift`, the `.local` case of `MCPServerConfig`, and local branches in `MCPToolSourceOperation` and `MCPToolSourceRuntime`; add the catalog, `tools/call` operation, and Keychain token storage.
- `Valdis/Core/Errors/AppErrorCode.swift`: remove stdio and executable lookup MCP codes; add codes for disabled/unknown MCP tools and `tools/call` failures.
- `Valdis/Features/Setup/Steps/Tools/`: `ToolsSettingsFeature` observes the catalog and sends commands instead of owning inspection effects; `MCPServerRowView` gains the toggle and the expandable tool list.
- Tool pipeline: `ToolExecutorClient+Live.swift`, `LocalMessageFacet.runtimeToolCatalog(for:)`, and `ClientHub.mergeToolCatalog(... mcpTools:)`.
- Tests: remove `MCPStdioProcessTests` and `ShellExecutableLocatorTests`; update parser, operation, authorization, and Tools settings tests; add catalog and execution tests.
- Docs: `docs/architecture/tools.md` MCP section; `docs/tasks/mcp.md` removed.
- No migration: stdio and MCP tool execution have not shipped.

## Why

The current MCP layer is growing around a central runtime that owns reload generations, sessions, snapshots, and cleanup for every configured entry. This makes transport lifecycle an application-level concern even though the product needs a smaller contract: each `mcp.json` entry is an independent source of tool definitions with its own authorization and inspection result.

## What Changes

- Model every configured MCP entry as an immutable tool-source descriptor identified by its stable `serverName`.
- Replace the stateful aggregate runtime with a stateless per-source client that lists tools for one descriptor at a time.
- Let the consumer own presentation rows and independent loading results instead of duplicating snapshots inside MCP infrastructure.
- Remove global ownership of per-source sessions, reload generations, incremental snapshot assembly, and enabled state from the facade.
- Treat SDK clients, transports, local processes, and authorization adapters as operation-scoped infrastructure; retain only source-keyed in-memory authorization data that must survive between explicit authorization operations.
- Preserve the existing `mcp.json` format, local stdio and remote Streamable HTTP support, literal `env`/`headers`, and independent failure reporting.
- Exclude keep-alive, automatic restart/backoff, resources, prompts, sampling, roots, and elicitation from this change.

## Capabilities

### New Capabilities

- `mcp-tool-sources`: Defines how configured MCP entries become independent tool-source snapshots with authorization status, discovered tools, and isolated failures.

### Modified Capabilities

None.

## Impact

- Removes the internal ownership currently concentrated in `MCPServersClient` and `MCPServersRuntime`.
- Replaces `MCPServersClient` with a per-source dependency used by `ToolsSettingsFeature` and future tool catalog integration.
- Reuses the existing parser, validator, executable locator, transports, authorization infrastructure, and scoped session helper where they still match the new boundary.
- Requires focused tests for source reconciliation, independent inspection, authorization state, cancellation, and cleanup.
- Does not change user configuration or add a migration.

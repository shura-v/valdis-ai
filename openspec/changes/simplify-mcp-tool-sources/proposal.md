## Why

The current MCP layer is growing around a central runtime that owns reload generations, sessions, snapshots, and cleanup for every configured entry. This makes transport lifecycle an application-level concern even though the product needs a smaller contract: each `mcp.json` entry is an independent source of tool definitions with its own authorization and inspection result.

## What Changes

- Model every configured MCP entry as an immutable tool-source descriptor identified by its stable `serverName`.
- Replace the stateful aggregate runtime with a per-source client that inspects one descriptor at a time and returns a typed public-ready, signed-in-ready, or authorization-required result.
- Let the consumer own presentation rows and independent loading results instead of duplicating snapshots inside MCP infrastructure.
- Remove global ownership of per-source sessions, reload generations, incremental snapshot assembly, and enabled state from the facade.
- Treat SDK clients, transports, local processes, and browser-presentation adapters as operation-scoped infrastructure; retain one source-keyed in-memory OAuth authorization context where SDK token and dynamic-registration state must survive between inspection, Sign in, and Sign out operations.
- Use `https://valdis.app/oauth/callback` as the single claimed HTTPS redirect URI for interactive remote-source authorization on macOS and iOS. Authorization opens in `ASWebAuthenticationSession`; the callback returns through the associated domain. No loopback HTTP listener or custom URL scheme is introduced.
- Preserve the existing `mcp.json` format, local stdio and remote Streamable HTTP support, literal `env`/`headers`, and independent failure reporting.
- Exclude keep-alive, automatic restart/backoff, resources, prompts, sampling, roots, and elicitation from this change.

## Capabilities

### New Capabilities

- `mcp-tool-sources`: Defines how configured MCP entries become independent tool-source rows with typed inspection results, discovered tools, source-scoped authorization, and isolated failures.

### Modified Capabilities

None.

## Impact

- Removes the internal ownership currently concentrated in `MCPServersClient` and `MCPServersRuntime`.
- Replaces `MCPServersClient` with a per-source dependency used by `ToolsSettingsFeature` and future tool catalog integration.
- Reuses the existing parser, validator, executable locator, transports, authorization infrastructure, and scoped session helper where they still match the new boundary.
- Requires focused tests for source reconciliation, independent inspection, source-scoped authorization context retention, stale-result rejection, cancellation, and cleanup.
- Does not change user configuration or add a migration.

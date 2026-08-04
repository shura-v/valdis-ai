## Context

`MCPServersRuntime` currently owns a dictionary of connected `MCPServerSession` actors, reload generation state, aggregate snapshots, and cleanup. A session separately owns the SDK client, transport, optional local process, and a cached initialize/tools snapshot. `ToolsSettingsFeature` then stores another copy of the rows.

The retained sessions currently have no production consumer beyond setup inspection: tool execution does not use them. Authorization infrastructure is also not associated with a config entry in the live path. See `proposal.md` for the motivation and `specs/mcp-tool-sources/spec.md` for the target behavior.

## Goals / Non-Goals

**Goals:**

- Make a config entry a value descriptor rather than a long-lived runtime object.
- Make listing tools a scoped operation for exactly one descriptor.
- Keep UI state in the feature that renders it.
- Retain only the source-keyed OAuth data that must survive between explicit sign-in, inspection, and sign-out operations.
- Preserve independent progress and failure reporting without a global generation/session owner.

**Non-Goals:**

- Retaining MCP connections or local processes between operations.
- Executing tools or integrating MCP tools into inference.
- Adding source/tool enable preferences.
- Adding automatic reconnect, heartbeat, restart, or backoff.
- Supporting MCP resources, prompts, sampling, roots, or elicitation.

## Decisions

### 1. Config entries are immutable descriptors

`MCPConfigFileClient.reload()` continues to read and validate the managed file. Its result is projected into sorted descriptors containing only `serverName` and the existing typed local/remote config.

There is no `MCPToolSource` actor and no registry of source objects. `serverName` is the stable source identity already defined by `mcp.json`.

**Alternative considered:** retain one actor per source. Rejected because the source has no domain state beyond authorization data and a tool-list result owned by the consumer; object identity would primarily exist to retain connections.

### 2. One stateless dependency performs one source operation

Replace the aggregate `MCPServersClient` API with a per-source dependency shaped around:

```swift
struct MCPToolSourceClient: Sendable {
    var reconcileAuthorization: @Sendable ([MCPToolSourceDescriptor]) async -> Void
    var authorizationStatus: @Sendable (MCPToolSourceDescriptor) async -> MCPAuthorizationStatus
    var listTools: @Sendable (MCPToolSourceDescriptor) async throws -> [Tool]
    var signIn: @Sendable (MCPToolSourceDescriptor) async throws -> [Tool]
    var signOut: @Sendable (MCPToolSourceDescriptor) async -> Void
}
```

The exact result wrappers may follow existing dependency conventions, but operational methods remain per descriptor. `reconcileAuthorization` only removes stale authorization entries after config reload; it does not retain descriptors or construct source state. The dependency does not return aggregate snapshots and does not expose disconnect or lifecycle controls.

**Alternative considered:** keep `reload(update:)` and hide the existing runtime behind it. Rejected because the callback API requires the infrastructure layer to assemble and retain presentation state for all sources.

### 3. Connections are scoped implementation details

`listTools` performs one complete operation:

```text
descriptor
  -> create SDK client and transport
  -> launch local process when the descriptor is stdio
  -> initialize
  -> paginate tools/list
  -> disconnect and terminate operation-owned resources
  -> return [Tool]
```

Cleanup runs on success, failure, and cancellation. `MCPServerSession` may be narrowed into this scoped helper or replaced if inlining produces a smaller implementation. It must not cache a snapshot or escape into aggregate state.

Remote HTTP connection reuse remains an implementation detail of Foundation and the SDK. The application defines no keep-alive policy.

**Alternative considered:** retain initialized sessions for future tool calls. Rejected because there is no current consumer, it duplicates tool snapshots, and it introduces replacement/reconnect ownership before a requirement exists.

### 4. Authorization is the only retained MCP infrastructure state

A small authorization store is keyed by stable `serverName` and the authorization-relevant source definition. It owns only SDK token/registration data needed by explicit Sign in, authenticated inspection, and Sign out.

The store removes an entry when the source disappears or its authorization-relevant definition changes. It owns no tools, rows, clients, transports, processes, tasks, or aggregate source list. Local sources and remote sources that do not require interactive authorization do not allocate OAuth state.

Background `listTools` may consume existing authorization data but cannot start browser presentation. `signIn` is the only interactive operation. Protocol or transport failures remain `AppError`; they are not parsed or reclassified as authorization state.

**Alternative considered:** retain the current single global coordinator. Rejected because its token and callback state cannot be attributed to a config entry and concurrent sources would share unrelated authorization state.

### 5. The feature owns rows and concurrency

`ToolsSettingsFeature` owns `[MCPToolSourceRow]`. On Reload it:

1. cancels prior per-source effects;
2. loads and validates descriptors;
3. reconciles source-keyed authorization data;
4. replaces rows with `loading` or `notAuthorized` values;
5. starts one cancellable `listTools` effect per inspectable descriptor and updates only the matching row as each effect completes.

Cancellation uses a stable per-source TCA cancellation ID and checks cancellation before sending a result. A source result carries only `serverName`, authorization/inspection state, and tools; SDK `Initialize.Result` is not UI state.

This keeps progressive rendering without `reloadGeneration`, a session dictionary, an aggregate snapshot dictionary, or an infrastructure callback stream.

**Alternative considered:** return the full list after all inspections complete. Rejected because a stalled source would delay every ready source.

## Risks / Trade-offs

- **Repeated initialization may be slower than retaining sessions** -> Accept the cost for the current inspection-only contract and measure a real user-facing problem before adding reuse.
- **Some MCP implementations may expect connection-scoped state or notifications** -> Such behavior is outside the tool-source contract; add it only with a concrete capability requirement.
- **Moving orchestration into TCA can enlarge the reducer** -> Keep source operations in the dependency and limit reducer work to row replacement, cancellation, and result routing.
- **Authorization storage can become a new general runtime** -> Constrain it to source-keyed SDK authorization data and test that it owns no tools or connection resources.

## Migration Plan

1. Introduce descriptor, row state, per-source client, and source-keyed authorization storage alongside the existing aggregate API.
2. Move scoped initialize/tools-list/cleanup behavior behind the per-source client and update focused tests.
3. Switch `ToolsSettingsFeature` to own rows and launch independent per-source effects.
4. Remove `MCPServersRuntime`, aggregate snapshots, retained sessions, `reloadGeneration`, `disconnectAll`, and hardcoded `isEnabled` state.
5. Remove or narrow stale helpers and tests after verifying they have no remaining consumer.

This is an internal cutover in a closed system. It requires no config or stored-data migration and keeps no compatibility facade after the new path is active.

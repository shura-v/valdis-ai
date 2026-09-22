## Context

`MCPServersRuntime` currently owns a dictionary of connected `MCPServerSession` actors, reload generation state, aggregate snapshots, and cleanup. A session separately owns the SDK client, transport, optional local process, and a cached initialize/tools snapshot. `ToolsSettingsFeature` then stores another copy of the rows.

The retained sessions currently have no production consumer beyond setup inspection: tool execution does not use them. Authorization infrastructure is also not associated with a config entry in the live path. See `proposal.md` for the motivation and `specs/mcp-tool-sources/spec.md` for the target behavior.

## Goals / Non-Goals

**Goals:**

- Make a config entry a value descriptor rather than a long-lived runtime object.
- Make typed inspection a scoped operation for exactly one descriptor.
- Keep UI state in the feature that renders it.
- Retain only the source-keyed OAuth data that must survive between explicit sign-in, inspection, and sign-out operations.
- Use one claimed HTTPS OAuth callback flow on both macOS and iOS.
- Keep each MCP catalog, its authorization state, and its operations with the local runtime that owns them.
- Preserve independent progress and failure reporting without a global generation/session owner.

**Non-Goals:**

- Retaining MCP connections or local processes between operations.
- Executing tools or integrating MCP tools into inference.
- Adding source/tool enable preferences.
- Adding automatic reconnect, heartbeat, restart, or backoff.
- Supporting MCP resources, prompts, sampling, roots, or elicitation.
- Starting a loopback HTTP listener or registering a custom callback URL scheme.
- Mixing a client's local MCP sources into a connected server runtime's MCP catalog.

## Decisions

### 1. Config entries are immutable descriptors

`MCPConfigFileClient.reload()` continues to read and validate the managed file. Its result is projected into sorted descriptors containing only `serverName` and the existing typed local/remote config.

There is no general `MCPToolSource` actor and no registry of transport/session-owning source objects. `serverName` is the stable source identity already defined by `mcp.json`. The source-scoped OAuth context in Decision 4 is the only retained per-source actor because the pinned SDK keeps dynamic-registration and token state inside its `OAuthAuthorizer` instance.

**Alternative considered:** retain one actor per source. Rejected because the source has no domain state beyond authorization data and a tool-list result owned by the consumer; object identity would primarily exist to retain connections.

### 2. One stateless dependency performs one source operation

Replace the aggregate `MCPServersClient` API with a per-source dependency shaped around:

```swift
struct MCPToolSourceClient: Sendable {
    var reconcileAuthorization: @Sendable ([MCPToolSourceDescriptor]) async -> Void
    var inspect: @Sendable (MCPToolSourceDescriptor) async throws -> MCPToolSourceInspection
    var signIn: @Sendable (MCPToolSourceDescriptor) async throws -> MCPToolSourceInspection
    var signOut: @Sendable (MCPToolSourceDescriptor) async -> Void
}

enum MCPToolSourceInspection: Equatable, Sendable {
    case ready(tools: [Tool], access: MCPToolSourceAccess)
    case authorizationRequired
}

enum MCPToolSourceAccess: Equatable, Sendable {
    case `public`
    case signedIn
}
```

The exact result wrappers may follow existing dependency conventions, but operational methods remain per descriptor. `inspect` discovers whether a remote source is public or requires authorization by performing the non-interactive protocol operation; absence of stored credentials is not an authorization-status result. `signIn` performs the explicit interactive flow and returns the subsequent typed inspection result. `reconcileAuthorization` only removes stale authorization contexts after config reload; it does not retain descriptors or construct source state. The dependency does not return aggregate snapshots and does not expose disconnect or lifecycle controls.

**Alternative considered:** keep `reload(update:)` and hide the existing runtime behind it. Rejected because the callback API requires the infrastructure layer to assemble and retain presentation state for all sources.

### 3. Connections are scoped implementation details

`inspect` performs one complete operation:

```text
descriptor
  -> create SDK client and transport
  -> launch local process when the descriptor is stdio
  -> initialize
  -> paginate tools/list
  -> disconnect and terminate operation-owned resources
  -> return ready(tools, access) or authorizationRequired
```

Cleanup runs on success, failure, and cancellation. `MCPServerSession` may be narrowed into this scoped helper or replaced if inlining produces a smaller implementation. It must not cache a snapshot or escape into aggregate state.

Remote HTTP connection reuse remains an implementation detail of Foundation and the SDK. The application defines no keep-alive policy.

**Alternative considered:** retain initialized sessions for future tool calls. Rejected because there is no current consumer, it duplicates tool snapshots, and it introduces replacement/reconnect ownership before a requirement exists.

### 4. A source-scoped OAuth context retains the SDK authorizer

An authorization registry is keyed by stable `serverName` plus the authorization-relevant source definition. Each allocated entry is an `MCPAuthorizationContext` actor that retains exactly one SDK `OAuthAuthorizer` and serializes authorization work for that source. Retaining the authorizer is required because the pinned SDK's public token storage covers access/refresh tokens while dynamic-registration client state remains private mutable state on the authorizer instance.

The registry removes a context when the source disappears, its authorization-relevant definition changes, or the user explicitly signs out. A context owns no tools, rows, SDK client, transport, protocol session, local process, inspection task, or aggregate source list. Different sources use different contexts and can progress independently.

Background `inspect` may use an existing context for silent token attachment or refresh but cannot start browser presentation. A missing context does not imply authorization is required: inspection first attempts the remote source and returns `ready(..., .public)` when it succeeds without OAuth. Only a typed non-interactive authorization outcome becomes `authorizationRequired`; protocol and transport failures remain `AppError` and are not string-parsed or reclassified. `signIn` is the only interactive operation and may allocate the source context.

**Alternative considered:** retain the current single global coordinator. Rejected because its token and callback state cannot be attributed to a config entry and concurrent sources would share unrelated authorization state.

### 5. The feature owns rows, operation identity, and concurrency

`ToolsSettingsFeature` owns `[MCPToolSourceRow]`. On Reload it:

1. cancels prior per-source effects;
2. loads and validates descriptors;
3. reconciles source-keyed authorization data;
4. replaces rows with `loading` values carrying fresh row-owned `inspectionID` values;
5. starts one cancellable `inspect` effect per descriptor and updates only the row whose `serverName` and `inspectionID` both match as each effect completes.

Cancellation uses a stable per-source TCA cancellation ID and checks cancellation before sending a result. Every inspection action also carries its row-owned `inspectionID`; the reducer rejects a queued stale result even when its `serverName` matches a row created by a later Reload or runtime switch. This operation identity is local to the row, is not a connection identifier, and does not recreate a global reload generation. A source result carries only `serverName`, `inspectionID`, and the typed inspection result or `AppError`; SDK `Initialize.Result` is not UI state.

This keeps progressive rendering without `reloadGeneration`, a session dictionary, an aggregate snapshot dictionary, or an infrastructure callback stream.

**Alternative considered:** return the full list after all inspections complete. Rejected because a stalled source would delay every ready source.

### 6. Interactive OAuth uses one claimed HTTPS callback on Apple platforms

The existing authorization-adapter boundary presents `ASWebAuthenticationSession` on both macOS and iOS. It configures the session with `ASWebAuthenticationSession.Callback.https(host:path:)` for the exact redirect URI `https://valdis.app/oauth/callback`. The same URI is supplied to OAuth authorization requests and dynamic client registration.

Only an explicit source-scoped Sign in operation may present the browser session. The adapter returns the callback result to that source operation; background `listTools` remains non-interactive. Callback host/path mismatches, invalid OAuth state, and cancellation become `AppError` and do not retain credentials.

The MCP dependency, authorization registry, and source contexts do not expose `AppKit`, `UIKit`, presentation anchors, or application URL-routing APIs. Platform-specific browser presentation stays inside the authorization adapter and runs on the main actor where required by `AuthenticationServices`.

The shared app target declares `webcredentials:valdis.app` for the claimed HTTPS callback and `applinks:valdis.app` for the universal-link association. The deployed AASA document maps `C2C3NQGB9M.app.valdis` in both services and maps `/oauth/callback` in `applinks`; it is served directly from `https://valdis.app/.well-known/apple-app-site-association` with `Content-Type: application/json` and no redirect. These are required deployment inputs for both platforms, not runtime fallbacks.

**Alternative considered:** start a localhost callback listener. Rejected because it adds listener lifecycle and is not a shared iOS/macOS contract. A custom URL scheme was also rejected because the claimed HTTPS association binds the callback to the application and domain without adding a second redirect mechanism.

### 7. MCP catalog ownership follows the selected runtime

MCP inspection, authorization, and later execution stay on the device that owns the selected runtime. A macOS local runtime supports local stdio and remote Streamable HTTP sources. An iOS local runtime supports remote Streamable HTTP sources only; a local stdio descriptor produces an explicit unsupported-platform `AppError` without attempting process launch.

When an iOS or macOS client selects a server runtime, the server's MCP catalog is a black box owned by that runtime. The client may send only the general intent to use server-supplied tools. It does not inspect, configure, authorize, or display individual server MCP sources, and it does not contribute its own local MCP sources to the server catalog.

Switching between local and server runtimes selects the corresponding runtime's MCP catalog and authorization state; catalogs and OAuth state are not merged or transferred. `ASWebAuthenticationSession` always completes the local authorization operation that opened it. Authorization URLs and callback URLs do not cross the realtime boundary.

Runtime selection is an activation gate, not a configuration or authorization mutation. Selecting a server runtime cancels local inspection effects and cleans up their operation-owned resources, while leaving the managed `mcp.json`, its descriptors, and unchanged source-scoped authorization entries intact. Local rows may remain visible as a separate disabled local-runtime section; they are never presented as part of the active server catalog.

Authorization reconciliation runs only against descriptors obtained from a successful local `mcp.json` reload. It is never called with an empty descriptor list merely because a server runtime was selected or local rows became inactive. Explicit Sign out, source removal, and authorization-relevant descriptor changes remain the only runtime events that clear a source entry.

Returning to the local runtime rereads `mcp.json` and starts fresh per-source inspections instead of publishing a cached inspection result. Unchanged in-memory authorization state may be reused for silent token attachment or refresh. If interaction is still required, the row becomes `notAuthorized`; background inspection does not open the browser.

**Alternative considered:** combine client-local and server-owned MCP catalogs while using a server runtime. Rejected because it would require cross-runtime tool identity, routing, authorization ownership, cancellation, and execution contracts that are outside this inspection-only change.

## Risks / Trade-offs

- **Repeated initialization may be slower than retaining sessions** -> Accept the cost for the current inspection-only contract and measure a real user-facing problem before adding reuse.
- **Some MCP implementations may expect connection-scoped state or notifications** -> Such behavior is outside the tool-source contract; add it only with a concrete capability requirement.
- **Moving orchestration into TCA can enlarge the reducer** -> Keep source operations in the dependency and limit reducer work to row replacement, cancellation, and result routing.
- **The authorization context can become a new general runtime** -> Constrain it to one source-keyed SDK `OAuthAuthorizer`, serialize only that source's authorization work, and test that it owns no tools or connection resources.
- **A cancelled effect may already have queued a result** -> Require the result's row-owned `inspectionID` to match current state in addition to the stable `serverName`.
- **The claimed HTTPS association can be missing or misconfigured in a build or deployment** -> Keep one exact entitlement/AASA/redirect-URI contract, verify it for both platforms, and surface authorization failure as `AppError` without switching to another callback mechanism.
- **A client may appear to lose its local MCP sources after selecting a server runtime** -> Treat runtime selection as the catalog boundary and keep UI terminology limited to the general server-tools intent rather than presenting a merged catalog.
- **Runtime switching can accidentally look like source removal during reconciliation** -> Reconcile authorization only from a successfully loaded local descriptor set and test that selecting a server runtime preserves local config and authorization state.

## Migration Plan

1. Keep the shared app target's associated-domain entitlement and the deployed AASA/Caddy contract aligned with `https://valdis.app/oauth/callback`.
2. Introduce descriptor, typed inspection and row state, per-source client, and the source-keyed authorization-context registry alongside the existing aggregate API.
3. Implement the shared `ASWebAuthenticationSession` adapter and connect it only to explicit source-scoped Sign in.
4. Enforce macOS local/remote and iOS remote-only source handling without crossing the realtime runtime boundary.
5. Make runtime selection cancel or activate local source operations without mutating local config or source-scoped authorization state.
6. Move scoped initialize/tools-list/cleanup behavior behind typed per-source inspection and update focused tests.
7. Switch `ToolsSettingsFeature` to own rows and fresh `inspectionID` values and launch independent per-source effects.
8. Remove `MCPServersRuntime`, aggregate snapshots, retained sessions, `reloadGeneration`, `disconnectAll`, and hardcoded `isEnabled` state.
9. Remove or narrow stale helpers and tests after verifying they have no remaining consumer.

This is an internal cutover in a closed system. It requires no config or stored-data migration and keeps no compatibility facade after the new path is active.

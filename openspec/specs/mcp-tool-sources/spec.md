# MCP Tool Sources Specification

## Purpose

Defines a small MCP boundary in which every configured entry independently supplies a typed inspection result, tool definitions when ready, and an explicit source status.

## Requirements

### Requirement: Config entries define tool sources
The system SHALL represent every valid entry in `mcp.json` as one MCP tool source identified by the entry's stable `serverName`.

#### Scenario: Mixed local and remote entries
- **WHEN** a valid config contains local stdio and remote Streamable HTTP entries
- **THEN** the source list contains one independently identifiable source for every entry

#### Scenario: Entry removed from config
- **WHEN** Reload reads a config from which an entry has been removed
- **THEN** the resulting source list no longer contains that source

### Requirement: Reload produces fresh source results
The system SHALL reread and validate `mcp.json` on every Reload and SHALL inspect every valid source without reusing a previous inspection result as a substitute for the new operation.

#### Scenario: Unchanged config is reloaded
- **WHEN** the user reloads a valid config whose contents have not changed
- **THEN** every configured source performs a new inspection and publishes the result of that inspection

#### Scenario: Config validation fails
- **WHEN** Reload encounters malformed JSON or an invalid source definition
- **THEN** Reload reports the config error before starting source inspection

#### Scenario: Replaced inspection completes late
- **WHEN** an inspection result arrives after Reload or runtime switching has replaced that row's active inspection
- **THEN** the result is discarded unless both its `serverName` and row-owned `inspectionID` match the row's current inspection
- **AND** no global reload generation or connection identifier is introduced

### Requirement: Source state describes the tool-list outcome
Each source row SHALL expose exactly one state: `loading`, `ready(tools, access)`, `notAuthorized`, or `failed(AppError)`, where ready access is either `public` or `signedIn`. Non-interactive inspection SHALL return a typed result of either `ready(tools, access)` or `authorizationRequired`. A source SHALL become `notAuthorized` only from `authorizationRequired` and SHALL NOT infer authorization from missing stored credentials or an unrelated transport or protocol error.

#### Scenario: Public source returns tools
- **WHEN** source initialization and `tools/list` succeed without OAuth credentials
- **THEN** inspection returns `ready` with `public` access
- **AND** the source row contains the complete discovered tool list

#### Scenario: Signed-in source returns tools
- **WHEN** source initialization and `tools/list` succeed using its source-scoped OAuth context
- **THEN** inspection returns `ready` with `signedIn` access
- **AND** the source row contains the complete discovered tool list

#### Scenario: Interactive authorization is required
- **WHEN** a remote source cannot be inspected without user authorization
- **THEN** inspection returns `authorizationRequired`
- **AND** its row state is `notAuthorized`
- **AND** background inspection does not open a browser

#### Scenario: Non-authorization failure
- **WHEN** a source cannot initialize or list tools for a reason other than required user authorization
- **THEN** its state is `failed` with an `AppError` and is not reclassified as `notAuthorized`

### Requirement: Sources operate independently
An operation for one source SHALL NOT block another source from publishing its own result, and a failure for one source SHALL NOT replace or invalidate another source's result.

#### Scenario: One source stalls
- **WHEN** one source remains in `loading` while another completes inspection
- **THEN** the completed source publishes its result without waiting for the stalled source

#### Scenario: One source fails
- **WHEN** one source fails while another returns tools
- **THEN** the source list contains the failed state for the first source and the authorized tool list for the second source

### Requirement: Authorization is source-scoped and explicit
Sign-in and sign-out SHALL target one named source, and authorization work for that source SHALL NOT mutate any other source. A source-scoped authorization context SHALL retain one SDK OAuth authorizer so its access/refresh tokens and dynamic-registration state survive between that source's operations in memory. The context SHALL serialize authorization work for its source and SHALL own no transport, protocol session, process, tools, rows, or inspection results.

#### Scenario: User signs in
- **WHEN** the user starts Sign in for a source in `notAuthorized`
- **THEN** only that source's authorization context runs interactive authorization
- **AND** the source performs a new inspection and republishes its typed result after authorization completes

#### Scenario: User signs out
- **WHEN** the user signs out of a source with `signedIn` access
- **THEN** only that source clears and removes its in-memory authorization context
- **AND** a subsequent non-interactive inspection determines whether the source is `public` ready or requires authorization

#### Scenario: Authorization-relevant source definition changes
- **WHEN** Reload changes or removes a source definition associated with in-memory authorization data
- **THEN** the previous authorization context is removed and is not applied to the changed or removed source

#### Scenario: Different sources authorize concurrently
- **WHEN** authorization operations run for different source descriptors
- **THEN** each operation uses its own source-scoped authorization context
- **AND** serialization inside one context does not block authorization work owned by another source

### Requirement: Interactive authorization returns through a claimed HTTPS callback
The system SHALL use `https://valdis.app/oauth/callback` as the exact redirect URI for OAuth authorization and dynamic client registration. Explicit Sign in on macOS and iOS SHALL present `ASWebAuthenticationSession` configured for this claimed HTTPS callback. The system SHALL NOT start a loopback HTTP listener or register a custom URL scheme.

#### Scenario: User starts interactive authorization
- **WHEN** the user selects Sign in for a remote source
- **THEN** the system opens its authorization page in `ASWebAuthenticationSession`
- **AND** requests the exact redirect URI `https://valdis.app/oauth/callback`

#### Scenario: Authorization callback succeeds
- **WHEN** the browser returns a valid OAuth response to the exact claimed HTTPS callback
- **THEN** the session validates the OAuth response and completes Sign in for that source

#### Scenario: Authorization callback is rejected
- **WHEN** the callback has an unexpected host or path, invalid OAuth state, or reports cancellation
- **THEN** Sign in fails for that source with an `AppError`
- **AND** no authorization credentials are accepted

#### Scenario: Claimed HTTPS association is deployed
- **WHEN** the app is distributed for macOS or iOS
- **THEN** it declares `webcredentials:valdis.app` and `applinks:valdis.app`
- **AND** `https://valdis.app/.well-known/apple-app-site-association` returns `200` without a redirect
- **AND** its `application/json` body includes `C2C3NQGB9M.app.valdis` in `webcredentials`
- **AND** its `applinks` entry maps `C2C3NQGB9M.app.valdis` to `/oauth/callback`

### Requirement: MCP operations stay with the local runtime owner
The system SHALL perform source inspection and authorization on the same device that owns the local MCP runtime. A macOS local runtime SHALL support local stdio and remote Streamable HTTP sources. An iOS local runtime SHALL support remote Streamable HTTP sources only. A client connected to a server runtime SHALL treat that server's MCP configuration, status, and authorization as server-owned state.

#### Scenario: iOS local runtime inspects a remote source
- **WHEN** an iOS local runtime inspects or authorizes a remote Streamable HTTP source
- **THEN** the operation runs locally on iOS
- **AND** an interactive callback returns to the initiating iOS operation

#### Scenario: iOS local runtime encounters a stdio source
- **WHEN** an iOS local runtime loads a local stdio source definition
- **THEN** that source fails with an explicit unsupported-platform `AppError`
- **AND** no process launch is attempted

#### Scenario: Client uses a server runtime
- **WHEN** an iOS or macOS client is connected to a server runtime
- **THEN** the client does not inspect, configure, authorize, or display the server's individual MCP sources
- **AND** the client may expose only the general intent to use tools supplied by the server
- **AND** the client's local MCP sources are not merged into or contributed to the server runtime's MCP catalog

#### Scenario: OAuth callback stays with its runtime owner
- **WHEN** local MCP authorization opens `ASWebAuthenticationSession`
- **THEN** the callback completes the authorization operation on that same device
- **AND** the authorization URL or callback URL is not forwarded through realtime to another runtime

### Requirement: Runtime switching preserves local MCP configuration
Selecting a server runtime SHALL make the client's local MCP sources inactive without modifying its managed `mcp.json` or clearing source-scoped authorization state. Runtime selection SHALL NOT be treated as source removal or an authorization-relevant descriptor change.

#### Scenario: Client switches from local to server runtime
- **WHEN** a client with configured local MCP sources selects a server runtime
- **THEN** active local inspections are cancelled and their operation-scoped resources are cleaned up
- **AND** the local sources become inactive without writing an enabled-state change to `mcp.json` or another preference
- **AND** the local source descriptors and source-scoped in-memory authorization state are preserved

#### Scenario: Client returns to local runtime
- **WHEN** the client switches from a server runtime back to its local runtime
- **THEN** the system rereads `mcp.json` and performs a fresh inspection for every valid local source
- **AND** unchanged source-scoped authorization state may be reused
- **AND** background inspection does not open a browser

#### Scenario: Runtime switch does not reconcile against an empty catalog
- **WHEN** local MCP rows are inactive because a server runtime is selected
- **THEN** authorization reconciliation is not performed as if the local sources were removed
- **AND** authorization state is cleared only by explicit Sign out, source removal, or an authorization-relevant source-definition change

### Requirement: Source management hides connection lifecycle
The source-management contract SHALL expose config loading, typed per-source inspection, source-scoped authorization, and source results without exposing keep-alive, restart, backoff, transport, process, or protocol-session controls.

#### Scenario: Consumer lists MCP sources
- **WHEN** setup UI or tool-catalog integration requests MCP source information
- **THEN** it receives source identities, states, and tool definitions without managing connections or processes

#### Scenario: Source operation finishes or is cancelled
- **WHEN** source inspection or authorization finishes, fails, or is cancelled
- **THEN** resources created for that operation are cleaned up without a consumer-issued lifecycle command

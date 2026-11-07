## 1. Establish the claimed HTTPS callback

- [x] 1.1 Configure the shared app target with `webcredentials:valdis.app` and `applinks:valdis.app` for macOS and iOS.
- [x] 1.2 Publish and verify the AASA document with `C2C3NQGB9M.app.valdis` in `webcredentials`, its `applinks` mapping for `/oauth/callback`, HTTP `200`, no redirect, and `Content-Type: application/json`.

## 2. Define the source boundary

- [x] 2.1 Add the immutable MCP tool-source descriptor, typed inspection result `ready(tools, access: public|signedIn)` or `authorizationRequired`, and row state `loading`, `ready(tools, access)`, `notAuthorized`, or `failed(AppError)` without retained SDK initialization metadata; give each started row inspection a fresh row-owned `inspectionID`.
- [x] 2.2 Introduce `MCPToolSourceClient` as a per-descriptor dependency with typed inspect, sign-in, and sign-out operations plus deterministic `.noop` and test spy implementations; missing stored credentials must not act as an authorization-status preflight.
- [x] 2.3 Add a minimal authorization registry keyed by `serverName` plus the authorization-relevant descriptor, with one `MCPAuthorizationContext` actor retaining one SDK `OAuthAuthorizer` and serializing that source's authorization work; reconcile contexts only from a successfully loaded local descriptor set when config sources are removed or their authorization-relevant definitions change, while runtime selection alone must not clear a context.

## 3. Scope MCP operations and authorization

- [x] 3.1 Implement per-source non-interactive `inspect` as create client/transport/process, initialize, paginate `tools/list`, clean up on success, failure, or cancellation, and return typed public-ready, signed-in-ready, or authorization-required results; support local stdio only on macOS, support remote Streamable HTTP on macOS and iOS, and return an unsupported-platform `AppError` for iOS stdio without launching a process.
- [x] 3.2 Introduce one app-level macOS/iOS web-authentication boundary that presents `ASWebAuthenticationSession` with `ASWebAuthenticationSession.Callback.https(host:path:)` for `https://valdis.app/oauth/callback`, while keeping `AppKit`, `UIKit`, and presentation anchors out of `MCPToolSourceClient`.
- [x] 3.3 Supply the exact claimed HTTPS redirect URI to OAuth authorization and dynamic client registration, preserve SDK OAuth-state validation, and map callback mismatch or cancellation to `AppError` without retaining credentials.
- [x] 3.4 Implement explicit source-scoped Sign in and Sign out through the source's `MCPAuthorizationContext`, retaining SDK token and dynamic-registration state in its authorizer between operations, keeping background inspection non-interactive, deriving `notAuthorized` only from the typed `authorizationRequired` result, and preserving other failures as `AppError` without string parsing.
- [x] 3.5 Add focused tests for tool pagination, local/remote cleanup, and cancellation.
- [x] 3.6 Add focused tests for the shared macOS/iOS callback contract, remote-only iOS source handling, per-source authorization serialization and isolation, in-memory dynamic-registration retention, sign-out, and authorization-context reconciliation without a loopback listener, custom URL scheme, or realtime callback forwarding.

## 4. Move row ownership to setup

- [x] 4.1 Update `ToolsSettingsFeature` to load local descriptors for presentation, replace its rows, and launch one cancellable inspection effect per inspectable source only while the local runtime is selected.
- [x] 4.2 Route per-source ready, not-authorized, and failed results only when both `serverName` and row-owned `inspectionID` match the current row; retain cancellation checks and reject queued stale results after Reload or runtime switching without adding a global reload generation or connection identifier.
- [x] 4.3 Wire source-scoped Sign in and Sign out to local-runtime rows without exposing connection, process, restart, or keep-alive controls; when a server runtime is selected, keep local rows in a separate disabled local-runtime section, expose only the general server-tools intent as active, and never present a combined catalog.
- [x] 4.4 Implement transient runtime switching so local inspection effects are cancelled and cleaned up on `local → server`, while managed `mcp.json`, local descriptors, and unchanged source-scoped authorization state remain intact; perform a fresh non-interactive Reload on `server → local`.
- [x] 4.5 Add reducer tests proving progressive independent results, config-error behavior, reload replacement, source-scoped authorization actions, stale-result rejection, no mixed catalog, no authorization reconciliation against a transient empty catalog, and preserved config/auth across `local → server → local`.

## 5. Remove aggregate ownership

- [x] 5.1 Remove `MCPServersRuntime`, retained session dictionaries, `reloadGeneration`, aggregate callback snapshots, `disconnectAll`, and hardcoded `isEnabled` state after the new path is active.
- [x] 5.2 Narrow or remove `MCPServerSession`, cached snapshots, cleanup-task state, and standalone global authorization helpers that no longer have a consumer.
- [x] 5.3 Remove obsolete aggregate-runtime tests and verify every retained MCP helper and API has a current production or focused-test consumer.

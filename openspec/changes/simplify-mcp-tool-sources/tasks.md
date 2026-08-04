## 1. Define the source boundary

- [ ] 1.1 Add the immutable MCP tool-source descriptor and the row state `loading`, `notAuthorized`, `authorized(tools)`, and `failed(AppError)` without retained SDK initialization metadata.
- [ ] 1.2 Introduce `MCPToolSourceClient` as a per-descriptor dependency with authorization-status, list-tools, sign-in, and sign-out operations plus deterministic `.noop` and test spy implementations.
- [ ] 1.3 Add the minimal source-keyed authorization store and reconcile only its token/registration entries when config sources are removed or changed.

## 2. Scope MCP operations

- [ ] 2.1 Implement per-source `listTools` as create client/transport/process, initialize, paginate `tools/list`, and clean up on success, failure, or cancellation.
- [ ] 2.2 Implement explicit source-scoped Sign in and Sign out while keeping background inspection non-interactive and preserving non-authorization errors as `AppError`.
- [ ] 2.3 Add focused tests for tool pagination, local/remote cleanup, cancellation, authorization isolation, and authorization-store reconciliation.

## 3. Move row ownership to setup

- [ ] 3.1 Update `ToolsSettingsFeature` to load descriptors, replace its rows, and launch one cancellable inspection effect per inspectable source.
- [ ] 3.2 Route per-source authorized, not-authorized, and failed results into only the matching row, with cancellation checks that prevent replaced work from publishing.
- [ ] 3.3 Wire source-scoped Sign in and Sign out to the row UI without exposing connection, process, restart, or keep-alive controls.
- [ ] 3.4 Add reducer tests proving progressive independent results, config-error behavior, reload replacement, and source-scoped authorization actions.

## 4. Remove aggregate ownership

- [ ] 4.1 Remove `MCPServersRuntime`, retained session dictionaries, `reloadGeneration`, aggregate callback snapshots, `disconnectAll`, and hardcoded `isEnabled` state after the new path is active.
- [ ] 4.2 Narrow or remove `MCPServerSession`, cached snapshots, cleanup-task state, and standalone global authorization helpers that no longer have a consumer.
- [ ] 4.3 Remove obsolete aggregate-runtime tests and verify every retained MCP helper and API has a current production or focused-test consumer.

# Realtime Transport Refactor Plan

## Background and research summary

- `RealtimeAgent` implements the WebSocket transport and exposes event streams, send/receive helpers, and connection lifecycle management. It does not reference `RealtimeServerConnectionContext` directly; coupling happens one layer above in `RealtimeAgentConnectionCoordinator`, which inspects both `AppSettings.realtimeWebSocketURL` and the server context before calling `agent.connect(url:)`.【F:Valdis/Core/Infrastructure/Networking/Realtime/RealtimeAgent.swift†L18-L210】【F:Valdis/Features/Realtime/RealtimeAgentConnector.swift†L1-L101】
- `RealtimeServerConnectorCoordinator` keeps `RealtimeServerConnectionContext` in sync with local Vapor server state and mirrors remote host/port values from `AppSettings`. Because the agent connector blocks on `status != .connected` when a local server is requested, the agent indirectly depends on the context today.【F:Valdis/Features/Realtime/RealtimeServerConnector.swift†L218-L337】【F:Valdis/Features/Realtime/RealtimeAgentConnector.swift†L70-L101】
- Remote realtime coordinates are duplicated: the authoritative URL lives on the selected `ProviderInstance.baseURL`, but we also persist `realtimeRemoteServerHost`/`realtimeRemoteServerPort` on `AppSettings` and keep them in sync when workflows configure a server-backed provider. This duplication requires extra mutation plumbing in the workflow runtime and setup flows.【F:Valdis/Core/Domain/Models/ProviderInstance.swift†L9-L76】【F:Valdis/Core/Persistence/Stores/AppSettings.swift†L21-L133】【F:Valdis/Runtime/WorkflowRuntime.swift†L392-L471】
- Server-backed provider setup already normalises endpoints via `ServerBackedEndpoint`. Its `displayHost` helper feeds both the workflow UI and `AppSettings` copies of the host/port, which we can collapse by deriving realtime URLs from the stored provider snapshot instead.【F:Valdis/Core/Infrastructure/Networking/Realtime/ServerBackedEndpoint.swift†L10-L108】【F:Valdis/Features/Setup/Capability/Providers/ServerBackedSetupFeature.swift†L22-L272】
- `RealtimeAgent` currently lives under `Core/Infrastructure/Networking/Realtime`, while `ServerBackedProvider` resides in `Core/Infrastructure/Providers`. Consolidating transport code beside the provider session keeps the ownership boundary clear and follows the architecture doc’s guidance that sessions hide the transport client.【F:Valdis/Core/Infrastructure/Networking/Realtime/RealtimeAgent.swift†L1-L512】【F:Valdis/Core/Infrastructure/Providers/ServerBackedProvider.swift†L1-L212】【F:docs/architecture.md†L30-L87】

These findings confirm the intuition that the agent should become a pure transport owned by the server-backed provider/session, and that the duplicated settings can be removed once the UI reads realtime endpoints from provider data instead of global settings.

## Goals

1. Untangle realtime client connections from `RealtimeServerConnectionContext` so server-backed sessions can manage the transport without waiting on local server state.
2. Remove duplicated realtime endpoint fields from `AppSettings`, sourcing remote host/port data from `ProviderInstance.baseURL` instead.
3. Restructure files so that transport pieces (`RealtimeAgent`, endpoint helpers) live next to `ServerBackedProvider`, while shared realtime server utilities remain grouped under networking.
4. Preserve or improve diagnostics (logging, errors) during the migration and document the new ownership model for future work.

## Refactor plan

### Phase 0 – SwiftUI freeze for migration

> This freeze exists purely to unblock the transport relocation. There are no end users yet, so we intentionally skip UX polish and focus on a developer-friendly stub that keeps the app compiling while realtime infrastructure moves.

1. Introduce a minimal `ChatFeature` dedicated to the main conversation surface that always exposes an `.initializing` state. Render a centred activity indicator in `MainView` when this feature is active, but keep the surrounding `Group`/layout scaffolding intact so existing sections remain structurally present even though their descendants can no longer render. This preserves the current view hierarchy while making the freeze explicit and developer-driven; after the refactor there will be no code path that renders the previous child content, and `HealthCheck` continues to start as before.【F:Valdis/Features/Main/MainView.swift†L1-L200】【F:Valdis/Features/Chat/ChatFeature.swift†L1-L200】
2. Clarify the split between the client and server pieces before touching code. `RealtimeAgent` is the client transport that dials the websocket endpoint; the local `RealtimeServer` and its configuration flows in setup are separate features that continue to run unchanged during the freeze. Document this distinction inside the feature stub so follow-up phases do not blur ownership.
3. Strip SwiftUI of its direct `RealtimeAgent` dependencies by deleting `RealtimeAgentConnector`, `RealtimeAgentEventBridge`, and the associated bindings from `ValdisApp`/`AppEnvironmentCoordinator`. Replace the bindings with the new `ChatFeature` state so views no longer talk to the transport layer during the freeze.【F:Valdis/ValdisApp.swift†L27-L311】【F:Valdis/Core/Composition/AppEnvironmentCoordinator.swift†L13-L34】【F:Valdis/Features/Realtime/RealtimeAgentConnector.swift†L1-L101】【F:Valdis/Features/Realtime/RealtimeAgentEventBridge.swift†L1-L74】
4. Remove any remaining references to `AppSettings` or `RealtimeAgent` from `MainView` and its descendants. When chat views previously depended on the agent directly, stub them with inert bindings that satisfy SwiftUI without producing live transport state. Leave realtime server setup alone—the freeze does not alter server configuration or the setup flow’s context objects.【F:Valdis/Features/Main/MainView.swift†L1-L200】【F:Valdis/Features/Chat/ChatInterfaceView.swift†L1-L210】

### Phase 1 – Ownership and lifecycle boundaries

1. Introduce a lightweight `RealtimeTransport` protocol in `Core/Infrastructure/Providers/ServerBackedProvider` that abstracts the minimal API the provider/session needs (`connect`, `disconnect`, `send`, `events`, `waitUntilConnected`, `emitWithAck`). Update `ServerBackedProvider` to depend on the protocol instead of the concrete `RealtimeAgent` type.【F:Valdis/Core/Infrastructure/Providers/ServerBackedProvider.swift†L22-L211】
2. Move `RealtimeAgent` (and closely related helpers such as ACK waiters) into `Core/Infrastructure/Providers/ServerBacked` (new subfolder). Adjust imports and initialisation sites (`ValdisApp`, services) to instantiate the agent via the transport protocol. Remove `RealtimeAgentConnectionCoordinator`’s dependency on `RealtimeServerConnectionContext`; instead, let server-backed sessions/providers own connection retries based on selected provider metadata.【F:Valdis/ValdisApp.swift†L87-L311】【F:Valdis/Features/Realtime/RealtimeAgentConnector.swift†L1-L101】
3. Delete the SwiftUI-level `RealtimeAgentConnector` once the provider/session owns the lifecycle, and migrate any observers to session-scoped publishers. Update `AppEnvironmentCoordinator` to vend only the new transport abstraction.【F:Valdis/Core/Composition/AppEnvironmentCoordinator.swift†L13-L34】
4. Retire `RealtimeServerConnectionContext` in favour of provider-owned transport state, updating local server tooling (`RealtimeServerConnector`, setup views) to consume the new abstraction directly without an intermediate observable object.【F:Valdis/Features/Realtime/RealtimeServerConnectionContext.swift†L1-L120】【F:Valdis/Features/Realtime/RealtimeServerConnector.swift†L1-L337】【F:Valdis/Features/Setup/Steps/Server/ServerSetupView.swift†L1-L160】

### Phase 2 – Settings and endpoint sources

1. Remove `realtimeRemoteServerHost` and `realtimeRemoteServerPort` from `AppSettings`, `DefaultsService`, and any migration/reset helpers. Update UI and setup flows to read the active provider’s `baseURL` for display and validation rather than the global settings copy.【F:Valdis/Core/Persistence/Stores/AppSettings.swift†L21-L133】【F:Valdis/Core/Persistence/Stores/DefaultsService.swift†L19-L33】
2. Adjust `WorkflowRuntime.handleConfigureServerBacked` to stop mutating `AppSettings`. Instead, emit runtime events that the UI can observe to refresh provider snapshots. Ensure any health checks (e.g. `SetupHealthWorkflowRunner`) pull endpoints from provider storage.【F:Valdis/Runtime/WorkflowRuntime.swift†L392-L471】【F:Valdis/Features/Setup/Health/SetupHealthWorkflowRunner.swift†L122-L205】
3. Update `AppSettings.realtimeWebSocketURL` (or replace it with a helper owned by the session) so it derives URLs by combining the selected provider’s `baseURL` with the realtime path, falling back to the local port when `canUseLocalRealtimeServer` is true.【F:Valdis/Core/Persistence/Stores/AppSettings.swift†L34-L66】【F:Valdis/Core/Infrastructure/Networking/Realtime/ServerBackedEndpoint.swift†L10-L108】

### Phase 3 – File layout and shared utilities

1. Introduce folder structure `Core/Infrastructure/Providers/ServerBacked/Transport` for `RealtimeAgent` and related types. Keep server-side components (`RealtimeServerManager`, `RealtimeServer`, codecs) under `Core/Infrastructure/Networking/Realtime/Server`. Add a `Shared` subfolder for types used by both sides (`RealtimeEvent`, codecs if needed). Update project references in `Valdis.xcodeproj` accordingly.【F:Valdis/Core/Infrastructure/Networking/Realtime/RealtimeServerManager.swift†L1-L205】
2. Ensure SwiftUI connectors that remain (e.g. local server management) live under `Features/Realtime/Server` with clear dependency direction. Document the new layout in `docs/architecture.md`.
3. Run lint/build to confirm the Xcode project recognises the new paths. Update any tooling scripts referencing old locations.

### Phase 4 – Documentation and follow-up

1. Update `docs/architecture.md` to describe the split between provider-owned realtime transports and optional local server management. Add diagrams or tables if needed to clarify ownership boundaries.【F:docs/architecture.md†L30-L87】
2. Review `docs/codestyle.md` to ensure it captures any new Swift concurrency or logging guidance introduced during refactor. Amend if gaps appear.
3. Create migration notes (e.g. in `docs/workflow.md` or a new `docs/realtime-migration.md`) outlining how older settings will be pruned and how existing users will be migrated when the duplicated host/port keys disappear.

## Risks and mitigations

- **Provider/session lifecycle regressions.** Shifting connection management away from SwiftUI connectors means the provider must handle foreground/background transitions and retries. Mitigate by porting the existing logic from `RealtimeAgentConnectionCoordinator.ensureConnection` into the provider session and covering it with integration tests.【F:Valdis/Features/Realtime/RealtimeAgentConnector.swift†L70-L101】
- **Settings migration.** Removing persisted defaults risks leaving stale keys in user defaults. Plan a migration routine that clears old keys on launch and surfaces a one-time banner if realtime configuration must be re-entered.【F:Valdis/Core/Persistence/Stores/AppSettings.swift†L117-L133】
- **Project file churn.** Moving files between groups can desynchronise `Valdis.xcodeproj`. Validate group paths post-move and update shared schemes to include the new sources.【F:Valdis.xcodeproj/project.pbxproj†L1-L9999】

## Deferred follow-ups

- Instrument `RealtimeAgent` (or its replacement transport) with reconnect metrics once the new ownership settles. This will happen after the structural refactor, not during the initial split.

## Outstanding questions

- None at this time.


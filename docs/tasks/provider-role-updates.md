# Provider/Role Update Requirements

_Work-in-progress doc capturing requirements for keeping CapabilitySessionRegistry and UI in sync with persistent selection/provider state._

## Triggers
- **Role selection change**: whenever `RoleSelection` switches to a new provider instance id, Registry must rebuild the corresponding session (by capability).
- **Current provider edit**: when the active `ProviderInstance` changes its connection-critical fields (baseURL, auth, secret, etc.), Registry must refresh the capability session even if the selection instance ID stayed the same.
- **Setup/session parity invariant**: any setup screen that is visible on screen is guaranteed to reflect the active `RoleSelectionRecord`, so its `SessionStateFeature.State.sessionState(for:)` already corresponds to the provider shown in UI. Do **not** add extra “is this the right provider?” guards in reducers/views; if the session were mismatched, that would be a bug in the shared stores, not something setup should paper over.

## Goals (initial cut)
1. Make these triggers the only path to Registry updates (no manual refresh calls in views/reducers).
2. Ensure SwiftData replay on app launch drives Registry to the latest state before UI renders.
3. Surface the same state to UI via a CapabilityStore so setup screens/history/health use a single source of truth.

## Planned stores / observers
- ✅ `SessionStateFeature`: TCA store that subscribes to `CapabilitySessionRegistry` / `SessionStateRegistry`, exposing live `SessionState` per capability for every feature (setup, chat, health).
- ✅ `CapabilityStore`: list of current `RoleSelectionRecord` + active `ProviderSnapshot` per capability, backed by `RoleSelectionRepo.observe` and `ProviderInstanceRepo.observe` with `replayCurrent`.
- ✅ Registry itself subscribes directly to the same SwiftData streams so it can re-run `ensureSession(for:)` without any UI-driven refresh calls.

_More sections (setup layer requirements, observers, etc.) TBD as we refine the design._

## Pending UI migrations (CapabilityStore / SessionStateFeature)

Now that `CapabilityStore` + `SessionStateFeature` exist, we need to migrate the remaining SwiftUI/TCA surfaces that still observe storage and session clients directly. Current targets:

### Main toolbar (MainFeature/MainView) — ✅ done
- Toolbar logic now reads `.llm` state from the shared `SessionStateFeature` store and grabs provider snapshots from the new `CapabilityStore`, so reconnect badges stay visible even when the registry temporarily clears its live provider.
- `MainFeature` no longer observes `CapabilitySessionsClient` directly; keep using it as the reference pattern for wiring other reducers to the shared stores.

### Setup stack
- ✅ `CapabilitySetupFeature` now reads provider entries from `CapabilityStore.State.entry(for:)`, so provider lists + active selection/provider snapshots come from the single cache and the reducer no longer maintains duplicate `selectionRecord`/`providerSnapshots` state.
- ✅ `CapabilitySetupView` now scopes to the app-wide `StoreOf<SessionStateFeature>` for live session phases, so we retired the bespoke `SessionStateStore` environment object and the view binds directly to `SessionStateFeature.State.sessionState(for:)`.
- Provider-specific reducers (`LLMSelectionFeature`, `WhisperSelectionFeature`, `TTSSelectionFeature`) use `SelectionObserver` + `setupSelection`/`capabilitySessions` to hydrate provider snapshots and session states. Convert them to rely on injected `CapabilityStore` / `SessionStateFeature` slices, so they stop running their own AsyncStream pipelines. This will also let us delete `SelectionObserver`.
- `SetupTabsFeature` still depends on `SetupSessionsClient`/`SetupSelectionClient`. It should observe the shared stores for both selection (via `CapabilityStore`) and readiness (via `SessionStateFeature`) before we attempt to remove the setup-specific clients.
- **InitialSetup (onboarding) validity:** `InitialSetupView` threads `isValid` bindings down into every step (`ServerSetupView`, `CapabilitySetupView`). Once the above migrations land, we can derive validity directly from the shared stores: server step is always valid, LLM/STT/TTS steps are valid when `CapabilityStore.entry(for:)` has a provider + required resource and `SessionStateFeature` reports `.connected`. Add a reducer-level helper so `InitialSetupFeature`/`SetupTabsFeature` read those derived flags instead of relying on view bindings.
- **CapabilityStore validation hooks:** extend the existing reducer with capability-specific readiness data (e.g. STT requires a downloaded Whisper installable, checkable via `InstallableResourceRepo`). Downstream reducers (setup, onboarding, toolbar) should read “isReady / missingResource / installableStatus” from this store instead of duplicating validation logic or threading `isValid` bindings.

Once these consumers are moved, `SetupSelectionClient`/`SetupSessionsClient` can shed their “observe” surfaces (only keep the command-style helpers), and the toolbar/setup flows will finally read provider/session state from the single source of truth we just wired into the registry.

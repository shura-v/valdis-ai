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
- ✅ Provider-specific reducers (`LLMSelectionFeature`, `WhisperSelectionFeature`, `TTSSelectionFeature`) now read provider inventories + selection records from `CapabilityStore` and subscribe to session changes via the shared `SessionStateFeature` store. Selection views feed the shared entries via `.task(id:)`, so the reducers no longer spin up their own AsyncStream observers and `SelectionObserver` has been deleted, while the no-extra-guards invariant stays intact by trusting the shared stores. Resource/model lists only refresh once `SessionStateFeature` reports `.connected`, matching the setup/session parity rule without checking provider IDs or local state shadows.
- ✅ **Session/provider parity rule**: reducers may launch model/support/voice reloads only when `SessionStateFeature.State.sessionState(for:)` reports `.connected` **and** the session’s `provider.id` equals `CapabilityStore.State.Entry.provider?.id`. Advantages:
  1. UI vs registry always stay in sync because the store (what user sees) and the session (what actually connected) must match before IO starts.
  2. No pending flags — we simply wait for the condition and run the reload once it holds.
  3. Reconnects automatically refresh stale data since every fresh `.connected` for the same provider triggers the same flow.
  4. Provider switches cannot race: until the session flips to the new provider, IDs differ and no reload happens; once the registry finishes the handoff, the reload fires exactly once for the correct instance.
- `SetupTabsFeature` still depends on `SetupSessionsClient`/`SetupSelectionClient`. It should observe the shared stores for both selection (via `CapabilityStore`) and readiness (via `SessionStateFeature`) before we attempt to remove the setup-specific clients.
- ✅ `SetupSessionsClient` больше не принимает `ProviderSnapshot`: списки моделей/голосов, support и загрузки идут поверх активной capability-сессии, а провайдер берётся из `SessionStateFeature`/registry, так что setup редьюсеры полагаются только на фазу `.connected`.
- **Setup validity consumers:** `InitialSetupView` currently threads `isValid` bindings down into every step (`ServerSetupView`, `CapabilitySetupView`). Once the shared stores are in place, we can derive readiness centrally (session `.connected` + required resource present) and feed multiple surfaces from it: onboarding flow, `SetupTabs` badges, toolbar hints, etc. `InitialSetupFeature` and `SetupTabsFeature` should read those derived flags instead of maintaining per-view bindings or heuristics.
  - [x] Introduce `SetupValidityFeature` (store + reducer) that subscribes to `SessionStateFeature` phase changes and reads the latest provider/resource data from `CapabilityStore` on demand to emit per-capability validity status.
  - [x] Wire `SetupValidityFeature` into `ValdisApp` environment and expose it alongside the other shared stores.
  - [x] Replace the manual `isValid` bindings in `InitialSetupView`/`CapabilitySetupView` with derived flags from `SetupValidityFeature`.
    - [x] Add an `observe` surface to the Installable repo/client so installable changes can drive shared state updates (same AsyncStream approach as RoleSelection/Providers, no Combine).
    - [x] Expand `CapabilityStore` to surface the resource/installable layer alongside selection/providers (reuse the new observer or explicit refresh calls).
    - [x] Teach `SetupValidityFeature` to react to entry/resource changes (subscribe to `CapabilityStore` via its TCA publisher / dependency; re-derive validity straight from the latest store state without extra caching). _Decision_: do not deduplicate events—every signal triggers a fresh recompute for the affected capability.
    - [x] Extend `CapabilityStore` with explicit `roleSelectionUpdated` / `installableUpdated` events so `SetupValidityFeature` re-derives readiness as soon as those updates arrive (no per-reducer refresh hooks).
    - [x] `SetupValidityFeature` now performs async checks for installable-backed capabilities (STT verifies the actual downloaded model size) instead of trusting cached metadata.
    - [x] Capture capability inventories in shared state:
      - [x] Expand `SetupSessionsClient.runListModels` (and voice equivalents) to return structured `CapabilityInventoryItem` metadata instead of bare strings.
      - [x] Persist the latest inventory inside `SessionState` when probes succeed so consumers (SetupValidityFeature, setup reducers) can read it without issuing their own list calls.
      - [x] Update `LLMSelectionFeature`/`WhisperSelectionFeature`/`TTSSelectionFeature` to read availability from the shared inventory before validating selections; HealthCheck will later rely on the same data via SetupValidityFeature.
    - [x] Once central validity is accurate, finish removing the per-view `isValid` bindings and drive InitialSetup/SetupTabs solely from the shared store.
  - [x] Update `SetupTabsFeature` to scope to `SetupValidityFeature` for readiness decisions (instead of ad-hoc `SelectionStatus` heuristics).
  - [x] Add targeted tests for `SetupValidityFeature` (e.g. STT installable missing, TTS voice unset, server-backed LLM readiness) and update existing setup tests to rely on the new source of truth.

Once these consumers are moved, `SetupSelectionClient`/`SetupSessionsClient` can shed their “observe” surfaces (only keep the command-style helpers), and the toolbar/setup flows will finally read provider/session state from the single source of truth we just wired into the registry.

% Setup validation and aggregation plan

# Consolidate setup validation

## Context
- `SetupAggregator` already observes capability sessions, selections, and installables to power the health overlay and chat audio gate.
- `SetupValidityFeature` duplicates much of that logic just to drive the setup wizard/tabs, including the new language/resource checks.
- `SetupSessionsClient` wraps `CapabilitySessionsClient` with bespoke helpers, which causes extra indirection and makes it harder to reason about the single source of truth.

## Goals
1. Make `SetupAggregator` the place where we derive readiness (session status, resource availability, language mismatches) for every capability.
2. Have setup UI (InitialSetupView + SetupTabs) consume that single stream instead of maintaining a parallel validity reducer.
3. Remove the `SetupSessionsClient` shim so setup flows talk to `CapabilitySessionsClient` directly.

## Plan

### 1. Enrich SetupAggregator channels
- Reuse the validation semantics we added to `SetupValidityFeature`: selection present, provider/session connected, resource exists in `SessionState.inventory`, installables available (STT), AppSettings language matches provider support (STT/TTS), and the selected TTS voice’s language matches the global AppSettings language.
- Encode those checks inside `SetupAggregator.makeChannels` so each `CapabilityChannels` carries precise `ChannelStatus` values (`ok/missing/unavailable/languageMismatch`).
- Ensure the aggregator listens to `AppSettings` language changes (trigger refreshes for `.stt/.tts`), so channels react immediately when the user switches language.

### 2. Move setup UI onto SetupAggregator
- Update `SetupTabsFeature`/`SetupTabsView` to subscribe to `SetupAggregatorClient.subscribe()` and derive tab badges + preferred-step navigation from the channel statuses instead of `SetupValidityFeature`.
- Update `InitialSetupView` (and any other wizard surfaces) to read the same snapshots for enabling/disabling the Next button and marking steps complete.
- Once consumers no longer depend on `SetupValidityFeature`, delete that reducer/store/dependency wiring.

### 3. Retire SetupSessionsClient
- Audit all sites using `SetupSessionsClient` (aggregator, setup reducers, download flows) and replace calls with the equivalent `CapabilitySessionsClient` APIs (`current`, `observe`, `withLlmSession/withSttSession/withTtsSession`, `refreshInventory`).
- Keep shared helpers (e.g., download progress, model support waiting) as standalone utilities if needed, but remove the dedicated client layer.
- Remove the `SetupSessionsClient` files/dependency from DI once no call sites remain.

# Selection Feature

## Current state
- `SelectionFeature` (`Valdis/Features/Selection/SelectionFeature.swift`) gates the application shell. It runs `SelectionBootstrapper` on launch, starts the background `SelectionClient` stream, and exposes readiness/error flags so SwiftUI only renders once the first selection snapshot arrives.
- `SelectionClient` (`Valdis/Core/Dependencies/SelectionClient.swift`) is an actor that observes `StorageSelectionClient.observe`, resolves providers via `StorageProviderInstancesClient`, and applies aggregated selections through `CapabilitySessionsClient.updateSelection`. When the LLM provider changes it executes the reset sequence (`capabilitySessions.reset(.llm)`, `ChatClient.reset()`, `SessionKeepAliveClient.reset()`) before updating the registry.
- Setup, chat, history, and keep-alive reducers talk exclusively to dependency clients (`SetupSelectionClient`, `ChatSelectionClient`, `CapabilitySessionsClient`), so no SwiftUI environment objects or legacy adapters participate in the write path.
- `RoleSelectionSnapshot` now lives alongside the domain models and is used only by reducers that need to surface selection metadata; the old `SelectionContext`/SwiftUI shims have been removed.

## Goal
Keep selection orchestration actor/TCA-driven with zero SwiftUI coupling. Any follow-up work should focus on observability (logging/metrics), back-pressure protection when SwiftData emits bursts, and ensuring we can surface bootstrap errors without reintroducing environment shims.

## Implementation summary
1. **SelectionClient**
   - Provides a `stream()` API that yields `SelectionClientEvent.selectionApplied` whenever a new `CapabilitySessionSelection` is applied.
   - Dedupe updates per capability, resolves providers lazily, and enforces the legacy reset ordering before propagating LLM changes.
   - Ships with `.testValue` so reducers can exercise the lifecycle without spawning background tasks; dedicated unit tests cover reset ordering and change reapplication (`ValdisTests/SelectionClientTests.swift`).
2. **SelectionFeature**
   - Minimal reducer that kicks off bootstrap + the client stream, tracks readiness/errors, and restarts observation when the SwiftUI scene disappears.
   - `SelectionGateView` shows a progress indicator or retry UI based on state, replacing the previous `SelectionContextProvider` overlay.
3. **App integration**
   - `ValdisApp` instantiates the feature store, wires shared dependencies (`selectionClient`, `selectionBootstrapper`), and wraps the entire UI with `SelectionGateView`.
   - `SelectionContext`, `SelectionContextProvider`, and `SelectionWindowLifecycle` were deleted; all resets now happen inside the actor.
4. **Docs & cleanup**
   - `docs/architecture.md` and `docs/architecture/setup.md` describe the new pipeline. `docs/CHANGELOG.md` records the migration, and `docs/tasks/done/migration.md` Stage F reflects the adapter removal.

## Testing
- `ValdisTests/SelectionClientTests.swift` verifies the reset ordering and reapply behaviour when selections change.
- `swift test` remains the baseline regression suite; chat/root/history tests indirectly exercise the new pipeline via `CapabilitySessionsClient`.

## Open Questions
- Should we add structured logging/metrics around selection applications (provider IDs, durations) to make regressions easier to spot?
- Do we need throttling/debounce when SwiftData emits bursts (e.g. bulk edits during restore), or is the actor fast enough to forward events immediately?
- How should we surface bootstrap failures to end users? Current UI presents a retry button, but we might consider surfacing health-check alerts once telemetry is in place.

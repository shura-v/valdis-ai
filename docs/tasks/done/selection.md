# Selection Feature

## Current state
- `SelectionFeature` (`Valdis/Features/Selection/SelectionFeature.swift`) gates the application shell. It runs `SelectionBootstrapper` on launch, starts the background `SelectionClient` stream, and exposes readiness/error flags so SwiftUI only renders once the first selection snapshot arrives.
- `SelectionClient` (`Valdis/Core/Dependencies/SelectionClient.swift`) fans out one observer per capability, relays raw `RoleSelectionRecord?` values into `CapabilitySessionsClient.updateCapabilitySelection`, and emits capability-keyed events for `SelectionFeature`. Registry logic (including chat/session resets) now lives entirely behind `CapabilitySessionRegistry`.
- Setup, chat, history, and keep-alive reducers talk exclusively to dependency clients (`SetupSelectionClient`, `ChatSelectionClient`, `CapabilitySessionsClient`), so no SwiftUI environment objects or legacy adapters participate in the write path.
- `RoleSelectionSnapshot` now lives alongside the domain models and is used only by reducers that need to surface selection metadata; the old `SelectionContext`/SwiftUI shims have been removed.

## Goal
Keep selection orchestration actor/TCA-driven with zero SwiftUI coupling. Any follow-up work should focus on observability (logging/metrics), back-pressure protection when SwiftData emits bursts, and ensuring we can surface bootstrap errors without reintroducing environment shims.

## Implementation summary
1. **SelectionClient**
   - Provides a `stream()` API that yields `SelectionClientEvent.selectionApplied(capability:record:)` for every storage poke (including replayed `nil` records at launch).
   - Performs no dedupe beyond what storage emits and lets `CapabilitySessionRegistry` decide whether to reconnect, reuse, or reset chat/LLM.
   - Ships with `.testValue` so reducers can exercise the lifecycle without spawning background tasks; dedicated unit tests cover per-capability fan-out and registry failure propagation (`ValdisTests/SelectionClientTests.swift`).
2. **SelectionFeature**
   - Minimal reducer that kicks off bootstrap + the client stream, tracks readiness/errors, and restarts observation when the SwiftUI scene disappears.
   - `SelectionGateView` shows a progress indicator or retry UI based on state, replacing the previous `SelectionContextProvider` overlay.
3. **App integration**
   - `ValdisApp` instantiates the feature store, wires shared dependencies (`selectionClient`, `selectionBootstrapper`), and wraps the entire UI with `SelectionGateView`.
   - `SelectionContext`, `SelectionContextProvider`, and `SelectionWindowLifecycle` were deleted; all resets now happen inside the actor.
4. **Docs & cleanup**
   - `docs/architecture.md` and `docs/architecture/setup.md` describe the new pipeline. `docs/CHANGELOG.md` records the migration, and `docs/tasks/done/migration.md` Stage F reflects the adapter removal.

## Testing
- `ValdisTests/SelectionClientTests.swift` verifies per-capability forwarding, repeated pokes, and registry failure propagation.
- `swift test` remains the baseline regression suite; chat/root/history tests indirectly exercise the new pipeline via `CapabilitySessionsClient`.

## Open Questions
- Should we add structured logging/metrics around selection applications (provider IDs, durations) to make regressions easier to spot?
- Do we need throttling/debounce when SwiftData emits bursts (e.g. bulk edits during restore), or is the actor fast enough to forward events immediately?
- How should we surface bootstrap failures to end users? Current UI presents a retry button, but we might consider surfacing health-check alerts once telemetry is in place.

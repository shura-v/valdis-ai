# Selection Feature

## Goal
Replace the `SelectionContextProvider` view shim with a proper TCA-driven
selection pipeline that keeps `CapabilitySessionsClient` in sync with the user's
stored provider choices. The new flow should feel simple/explicit (no hidden
environment objects) and use actors/features instead of SwiftUI environment
plumbing.

## Scope
- introduce a `SelectionClient` actor that observes SwiftData, resolves
  `CapabilitySelection` snapshots, and talks to `CapabilitySessionsClient`;
- add a tiny `SelectionFeature` reducer that owns the client lifecycle and runs
  the sync work as soon as the app boots;
- expose the feature to the app shell (e.g. start it inside `ValdisApp`) and
  remove `SelectionContextProvider` / `.environment(\.selectionContext, …)` calls;
- ensure capability resets happen in the right order (reset before re-apply) and
  are driven by the feature, not ad-hoc SwiftUI tasks.

## Implementation Plan
1. **SelectionClient**
   - lives under `Valdis/Core/Dependencies`;
   - APIs: `func start() async`, `func stop() async`, `func apply(_ selection: CapabilitySelection) async`, `func reset(_ capability: Capability) async`, helpers for `observeSelections()`;
   - internally owns the old `SelectionContextProvider` logic (listens to
     `SelectionStore`, forwards to `CapabilitySessionsClient`, triggers resets,
     keeps history hooks together);
   - provide `.live` and `.testValue`.
2. **SelectionFeature**
   - reducer with a minimal state (`isRunning`, optional errors);
   - actions: `.onAppear`, `.selectionChanged`, `.resetCompleted`, `.failed(Error)`;
   - uses `@Dependency(\.selectionClient)` to kick off `start()` and to forward
     changes/resets in the right order.
3. **App integration**
   - instantiate a store in `ValdisApp`;
   - delete `SelectionContextProvider` view, replacing it with a `SelectionFeature`
     scoped store (e.g. run `.task` that dispatches `.onAppear`);
   - update views/features that previously read from `SelectionContext` to depend
     on `SelectionClient` or dedicated dependencies.
4. **Sessions + Setup alignment**
   - verify `SetupTabsFeature` / `CapabilitySetupFeature` now rely only on
     `SetupSessionsClient` and selection data provided by reducers, not via
     environment injections;
   - confirm session resets are sequenced before selection reapplication (fixes
     the regression noted in SelectionContextProvider).

## Testing
- unit tests for `SelectionClient` covering order: reset runs before `apply`;
- reducer tests ensuring `.onAppear` kicks off the sync and errors surface;
- integration test proving provider toggles re-establish LLM/STT/TTS sessions by
  calling `capabilitySessions.updateSelection` after resets.

## Open Questions
- Should `SelectionClient` own debounce/backoff when SwiftData emits rapid
  changes? (initial version can forward immediately);
- Do we need telemetry/logging hooks for selection changes? (nice-to-have);
- Is there still a use case for `SelectionContext` objects elsewhere? If not,
  plan for cleanup once the feature lands.

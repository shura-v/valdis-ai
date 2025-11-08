# Selection refactor

## Context
- SwiftUI views under `Setup` and `Main` still pull critical clients (`setupSessionsClient`, `setupSelectionClient`, `capabilitySessionsClient`) from `Environment`.
- These clients already have TCA dependency keys; duplicating the plumbing in SwiftUI leads to ad‑hoc `Task` management, dropped cancellations, and makes tests harder to write.
- Goal: terminate the custom environment keys and keep all streaming/selection logic inside reducers.

## Target state
1. Selection/resource reducers (`LLMSelectionFeature`, `WhisperSelectionFeature`, `TTSSelectionFeature`) observe session + selection streams themselves, emitting actions/state updates that SwiftUI can render directly.
2. `MainView` is backed by a `MainFeature` reducer that owns the `.llm` session observation instead of using `@Environment(\.capabilitySessionsClient)`.
3. No SwiftUI view depends on `setupSessionsClient`, `setupSelectionClient`, or `capabilitySessionsClient` environment keys; the keys/file are removed.

## Work breakdown
- [x] **Reducer instrumentation**  
  Add `.task` / observation actions per selection reducer, move provider snapshot hydration + payload assembly into reducers (with explicit `@Dependency` usage), and mirror the pattern for `CapabilitySetupViewFeature` if it only proxies session state.
- [x] **Setup UI cleanup**  
  Update `OllamaModelSetupView`, `WhisperSetupView`, `AppleTTSSetupView` to rely solely on store state and drop local `Task` storage in favour of `.task { await viewStore.send(.task).finish() }`.
- [x] **Capability selection orchestration**  
  If shared observation logic emerges, extract a lightweight helper reducer (e.g., `SelectionObserverFeature`) to avoid duplication and keep tests focused.
- [x] **Main surface**  
  Introduce `MainFeature` (state for navigation/sidebar flags + `llmSessionState`), update `RootView` to pass the store, and adjust `MainView` to rely on the reducer instead of environment hooks.
- [x] **Environment removal**  
  Delete `SetupEnvironment.swift`, remove `.environment(\.setupSessionsClient …)` / `.environment(\.setupSelectionClient …)` / `.environment(\.capabilitySessionsClient …)` calls from `ValdisApp`, and verify no remaining references via `rg`.

## Verification
- [ ] `swift test --filter Setup` plus targeted suites for selection reducers.
- [ ] Manual smoke of Setup tabs + Main chat after ensuring previews/build run clean with `-warn-concurrency`.

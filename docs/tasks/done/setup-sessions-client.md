# SetupSessionsClient

> **Status:** Historical reference from the original task handoff. The up-to-date
> setup contract now lives in `docs/architecture/setup.md`. Keep this file for
> background only; new work should follow the architecture doc.

## Goal
Provide setup features (LLM/STT/TTS/History) with a single entry point for reading
provider session state and executing capability-specific actions without touching
`ProviderDescriptor` or legacy `SessionsClient`. The client should:
- expose `SessionState` streams obtained from `CapabilitySessionsClient`;
- forward short-lived commands to already established capability sessions;
- centralise retry/logging policy so reducers stay declarative;
- resolve provider metadata via the active `SessionState` so setup views never juggle snapshots.

## API surface (draft)
`struct SetupSessionsClient` lives in `Valdis/Core/Dependencies` and wraps an
injected `CapabilitySessionsClient` plus lightweight helpers.

- `func current(_ capability: Capability) async -> SessionState?`
- `func observe(_ capability: Capability) -> AsyncStream<SessionState>`
- `func runListModels(forceRefresh: Bool) async throws -> [CapabilityInventoryItem]`
- `func runListVoices(forceRefresh: Bool) async throws -> [CapabilityInventoryItem]`
- `func runLoadModelSupport() async throws -> STTModelSupport`
- `func runDownload(modelId: String, useBackgroundSession: Bool, onProgress: @escaping @Sendable (Double) -> Void) async throws`
- `func runProbeLLM() async throws`
- `func runProbeSTT() async throws`
- `func runProbeTTS() async throws`

Implementation notes:
- All command helpers call through `capabilitySessions.with*Session`, resolve the current provider via `capabilitySessions.current`, and never construct `ProviderDescriptor`.
- When a session is missing, throw `SetupSessionError.notConnected(capability:)`; reducers translate the error into UI feedback.
- Do not cache session handles; every command re-requests the connection through the registry to honour reconnections.
- Ensure helpers respect cancellation (propagate `CancellationError`).
- Surface minimal logging via `Logger(label: "SetupSessionsClient")` at `.debug` for command start/finish.

## Integration plan
1. Inject `SetupSessionsClient` into `DependencyValues` and provide `.live` factory
   by composing the existing `CapabilitySessionsClient`.
2. Extend `SelectionContextProvider` / `SetupDisplayContext` to hand the client to
   setup features via the environment; selection state remains the single source of
   provider snapshots.
3. Update reducers in the order LLM → STT → TTS → History:
   - replace stored `ProviderDescriptor` with `ProviderSnapshot` or IDs;
   - replace calls to `sessions.resolve*` with `setupSessions.run*` helpers;
   - move validation flags (requires connection, realtime, failure reason) to be
     derived from `SessionState` coming via `observe`.
4. Update SwiftUI views to stop constructing `ProviderDescriptor`. They pass
   snapshots obtained from selection state.
5. Rework `SetupHealthRunner` to use `SetupSessionsClient` for checks, falling
   back to `SessionState` when a capability is disconnected.
6. After all call sites migrate, delete legacy `SessionsClient` injections from
   setup features and mark the old client as deprecated for non-setup code.

## Testing
- Provide `.testValue` that offers deterministic streams and command closures.
- Add focused unit tests for each helper (model listing, downloads, probes) that
  verify `CapabilitySessionsClient.with*Session` is invoked and errors propagate.
- Extend existing reducer tests (`LLMSelectionFeatureTests`, `TTSSelectionFeatureTests`,
  `WhisperSelectionFeatureTests`) to validate behaviours when `SessionState` changes.
- Add integration-style test covering selection change → session reconnect →
  setup command execution to ensure state propagation stays in sync.

## Open questions
- Do we need throttling for repeated `runListModels`/`runDownload`? Probably not;
  rely on UI-level guards (`isLoading`).
- Should health checks reuse the same helpers or emit richer diagnostics? Initial
  implementation keeps helpers minimal; health-specific messaging can decorate
  errors without leaking legacy clients.

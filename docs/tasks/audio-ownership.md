# Audio Ownership

## Goal
Make `ChatAudioRuntime` the single owner of chat audio lifecycle/state management so that `ChatAudioFeature` becomes a UI adapter only.

Success means:
- no hidden lifecycle bridge actions remain between reducer and runtime;
- reducer no longer participates in start/stop/restart sequencing;
- runtime no longer reads fallback state from reducer snapshots;
- all config/session/language/input lifecycle decisions happen inside runtime;
- feature only sends user intents and renders normalized runtime outputs.

## Acceptance
- [x] The work is not accepted if any known transitional ownership leftovers remain.
- [x] The work is not accepted if implementation leaves hanging bridge actions, fallback snapshot reads, or duplicated lifecycle owners in place.
- [x] The work is not accepted if the refactor introduces new lifecycle "hanging" paths, hidden follow-up actions, or fresh ownership ambiguities.
- [x] The work is not accepted unless the final state is simpler and more single-owned than before, with no new unresolved regressions introduced by the refactor.

## Checklist

- [x] Replace split runtime owners with one runtime-owned state machine.
  - Remove the current fragmented ownership model (`RestartRequestOwner`, `RuntimeViewStateOwner`, `AppLifecycleOwner`, task-owner glue) in favor of one runtime state owner.
  - Keep all engine state in that owner: lifecycle phase, restart intent, app active flag, config fingerprint, microphone status, and runtime-visible view state.
  - Remove all `fallbackState` bootstrapping from runtime APIs.

- [x] Remove reducer/runtime bridge actions.
  - Delete `._runtimeStartRecording`.
  - Delete `._runtimeStopRecording`.
  - Delete `._restartQueuedAfterStop`.
  - Make runtime execute `start/stop/restart` end-to-end internally instead of routing sequencing back through reducer actions.

- [x] Move lifecycle-driving observation into runtime.
  - Runtime should directly own setup/session/language/audio-input/app-lifecycle/transcription observation.
  - Stop forwarding raw lifecycle-driving events through reducer just so runtime can react later.
  - Keep reducer out of config/session change orchestration.

- [x] Remove config-diff orchestration from reducer.
  - Remove reducer-owned `RecordingKey` diffing.
  - Runtime should hold current config fingerprint and detect relevant changes itself.
  - Runtime should decide `noop / fail / stop / restart` on config changes without reducer participation.

- [x] Reduce `ChatAudioFeature.State` to UI-facing state only.
  - Remove engine-truth mirrors such as reducer-owned lifecycle/runtime state if they only duplicate runtime ownership.
  - Keep only UI-facing state needed for rendering and presentation.
  - Remove `runtimeOwnership` and any remaining reducer-side runtime bookkeeping.

- [x] Narrow reducer to intents and normalized outputs.
  - Reducer should only send user intents (`record`, `stop`, playback suppression, appear/disappear).
  - Reducer should only consume normalized runtime outputs, not raw lifecycle/control events.
  - Reducer must not make lifecycle transitions on `started/finished/error`.

- [x] Normalize runtime output contract.
  - Replace raw lifecycle/control callbacks with normalized runtime outputs for UI.
  - Runtime should emit user-facing state changes and transcript-ready outputs.
  - Reducer-side alert/delegate handling may remain, but only as presentation/integration, not lifecycle control.

- [x] Remove duplicate start-error delivery paths.
  - Ensure start failures are surfaced exactly once.
  - Do not combine runtime catch-and-send with the same failure already coming from observed transcription events.

- [x] Consume restart intent entirely inside runtime.
  - Restart intent must be consumed before reissuing start.
  - No queued restart should survive into the next `.started` and trigger an immediate stop again.
  - Foreground resume and retry-after-error must use the same consume-once semantics.

## Tests

- [x] Add/adjust runtime ownership tests.
  - Record from idle starts without internal bridge actions.
  - Stop from recording completes without reducer-owned follow-up.
  - Queued restart after stop is consumed exactly once.
  - Foreground restart after `didBecomeActive` is consumed exactly once.
  - Config change during `starting` performs the correct queued restart flow.

- [x] Add/adjust reducer-boundary tests.
  - Reducer no longer receives `._runtimeStartRecording`.
  - Reducer no longer receives `._runtimeStopRecording`.
  - Reducer no longer receives `._restartQueuedAfterStop`.
  - Reducer only processes normalized runtime outputs.

- [x] Keep regression coverage green.
  - Mic reconnect during startup still restarts correctly.
  - iOS app lifecycle interruption still stop/restarts correctly.
  - Stop failure with disconnected STT session returns to idle and deactivates audio session.
  - Stop failure with live session remains retryable without losing observation.
  - Start-time errors are not delivered twice.
  - Transcript delivery still works across stop/restart races.

## Notes
- This is a Big Bang ownership cleanup, not a temporary bridge-preserving migration.
- `SttSession` remains the owner of STT run lifecycle.
- `ChatAudioRuntime` becomes the owner of chat-audio lifecycle.
- `ChatAudioFeature` should end as a UI adapter only.

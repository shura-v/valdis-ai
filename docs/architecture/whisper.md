# Whisper Audio Chain

This note sketches how live audio chat flows from the UI down to WhisperKit and back. For the provider-agnostic STT lifecycle contract, see [stt.md](./stt.md).

## Parts
- **ChatAudioFeature** (`Valdis/Features/Chat/Audio/ChatAudioFeature.swift`) — drives the mic UI. It observes `CapabilitySessionsClient.observe(.stt)` for `SessionState`, gates recording on `.phase == .connected` + `provider.kind == .whisper`, and starts/stops transcription via `withSttSession { session, state in … }`. Transcription events arrive from `session.events()` and are forwarded into the reducer as `TranscriptionEvent` values; there is no direct dependency on WhisperKit or `WhisperTranscriberClient`.
- **SttSession** (`Valdis/Core/v2/Sessions/Stt/SttSession.swift`) — capability-agnostic session owner. In this chain it sits between chat audio and the Whisper capability.
- **WhisperSttCapability** (`Valdis/Core/v2/Capabilities/WhisperSttCapability.swift`) — concrete `SttCapability` that owns `WhisperTranscriberClient`. It resolves model/language, asks for mic permission, prepares WhisperKit, starts/stops the transcriber, forwards generation-tagged transcription events upward, and ignores stale Whisper callbacks on the Whisper boundary.
- **WhisperTranscriberClient** — WhisperKit wrapper (prep/start/stop/reset) used only inside the Whisper capability. It surfaces `AsyncStream<TranscriptionEvent>` and never leaks to features.

## Who pulls whom
- UI → `ChatAudioFeature` — handles user mic toggles (tap/stop) and subscribes to STT session state.
- ChatAudio → `CapabilitySessionsClient.withSttSession` — borrows the live `SttSession` handle and pairs it with the latest `SessionState` before issuing `startTranscribe`/`endTranscribe`.
- `SttSession` → `WhisperSttCapability` — delegates STT commands into the Whisper boundary.
- `WhisperSttCapability` → `WhisperTranscriberClient` (WhisperKit) — executes microphone/WhisperKit work and streams transcription snapshots upward as capability events.

## Event flow back up
WhisperKit emits transcript chunks plus `.started/.finished/.error` markers. `WhisperSttCapability` converts those into `SttSessionEvent.transcription` values and forwards them to `SttSession`. `ChatAudioFeature` stays WhisperKit-agnostic and only reacts to the normalized transcription stream that comes back from the session layer.

## Stop-path evidence
Current code evidence says Whisper stop is best-effort teardown, not a realistic provider failure path.

- `SttCapability.endTranscribe()` is now non-throwing in [`SttCapability.swift`](/Users/super/git/valdis-swift/Valdis/Core/v2/Capabilities/SttCapability.swift), which matches the real stop-path behavior.
- `WhisperSttCapability.endTranscribe()` just forwards into `performEndTranscribe()` in [`WhisperSttCapability.swift`](/Users/super/git/valdis-swift/Valdis/Core/v2/Capabilities/WhisperSttCapability.swift).
- `performEndTranscribe()` no longer checks for caller-task cancellation before teardown. It always:
  - bumps `transcriptionGeneration`
  - cancels the current transcription task
  - awaits `transcriber.stopRecording(nil)`
  - awaits `currentTask?.value`
  - clears local state
- `WhisperTranscriberClient.stopRecording` is non-throwing in [`WhisperTranscriberClient.swift`](/Users/super/git/valdis-swift/Valdis/Core/Dependencies/WhisperTranscriberClient.swift).
- `WhisperTranscriberRuntime.stopRecording(ifCurrent:)` is also non-throwing. It cancels the active task, emits `.finished`, stops the live transcriber, clears audio processor state, and resets language.
- iOS audio-session reset errors are explicitly swallowed inside `resetAudioSession()`: they are logged and not propagated.
- `currentTask?.value` in `performEndTranscribe()` cannot throw because `transcriptionTask` is `Task<Void, Never>`.

### Practical conclusion
For the current Whisper implementation, a normal stop does not have a real provider-thrown failure path. Stop is modeled as idempotent best-effort teardown even if the caller task was cancelled.

### Architectural implication
This is now reflected in the API:
- STT stop is non-throwing end-to-end (`SttCapability`, `SttSession`, `ChatAudioRuntime`)
- stop stays idempotent best-effort teardown
- runtime no longer needs extra states for a Whisper-specific "stop failed while still live" scenario that the current code does not actually produce

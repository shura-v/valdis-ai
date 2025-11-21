# Whisper Audio Chain

This note sketches how live audio chat flows from the UI down to WhisperKit and back. It focuses on who calls whom and what each layer depends on.

## Parts
- **ChatAudioFeature** (`Valdis/Features/Chat/Audio/ChatAudioFeature.swift`) — drives the mic UI. It observes `CapabilitySessionsClient.observe(.stt)` for `SessionState`, gates recording on `.phase == .connected` + `provider.kind == .whisper`, and starts/stops transcription via `withSttSession { session, state in … }`. Transcription events arrive from `session.events()` and are forwarded into the reducer as `TranscriptionEvent` values; there is no direct dependency on WhisperKit or `WhisperTranscriberClient`.
- **SttSession** (`Valdis/Core/v2/Sessions/Stt/SttSession.swift`) — capability-agnostic actor that forwards `startTranscribe`/`endTranscribe` into the wired capability, relays its `events()` to subscribers as `SttSessionEvent.transcription`, and tracks active `transcriptionID`s so teardown can call `endTranscribe` for any live stream.
- **WhisperSttCapability** (`Valdis/Core/v2/Capabilities/WhisperSttCapability.swift`) — concrete `SttCapability` that owns `WhisperTranscriberClient`. It resolves model/language, asks for mic permission, prepares WhisperKit, starts the transcriber, and converts every `TranscriptionEvent` to `SttSessionEvent.transcription` (plus emits `.error` on failures). `endTranscribe` stops the transcriber.
- **WhisperTranscriberClient** — WhisperKit wrapper (prep/start/stop/reset) used only inside the Whisper capability. It surfaces `AsyncStream<TranscriptionEvent>` and never leaks to features.

## Who pulls whom
- UI → `ChatAudioFeature` — controls user intents (auto-start/tap/stop) and subscribes to STT session state.
- ChatAudio → `CapabilitySessionsClient.withSttSession` — borrows the live `SttSession` handle and pairs it with the latest `SessionState` before issuing `startTranscribe`/`endTranscribe`.
- `SttSession` → `WhisperSttCapability` — delegates commands and fans out `SttSessionEvent` to all subscribers; manages lifecycle of active transcription IDs.
- `WhisperSttCapability` → `WhisperTranscriberClient` (WhisperKit) — executes microphone/WhisperKit work and streams transcription snapshots upward as capability events.

## Event flow back up
WhisperKit emits `TranscriptionEvent.partial/final/finished/error` → Whisper capability wraps them into `SttSessionEvent.transcription` (or `.error`) → `SttSession` broadcasts to subscribers → `ChatAudioFeature` consumes matching `transcriptionID` events to update UI state and auto-commit messages.

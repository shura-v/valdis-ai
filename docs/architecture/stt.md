# STT Lifecycle

This note describes the capability-agnostic STT lifecycle. It is the contract that every STT provider must fit, whether the concrete implementation is Whisper, ElevenLabs, or something else.

## Ownership
- **ChatAudioFeature** (`Valdis/Features/Chat/Audio/ChatAudioFeature.swift`) — UI only. It observes STT session state and reacts to normalized transcription events. It does not own STT run identity.
- **ChatAudioRuntime** (`Valdis/Features/Chat/Audio/ChatAudioRuntime.swift`) — owns the user-facing recording lifecycle for chat.
- **SttSession** (`Valdis/Core/v2/Sessions/Stt/SttSession.swift`) — owns the STT run state machine for a single capability session.
- **SttCapability** (`Valdis/Core/v2/Capabilities/SttCapability.swift`) — boundary protocol to a concrete STT engine/runtime.

## Core rule
`SttSession` chooses the active run on `startTranscribe`. Events never choose the active run on their own.

That means:
- `startTranscribe` reserves a new internal `generation` before any `await`.
- `SttSession` moves through `idle -> starting -> recording -> stopping -> idle`.
- `.started` and transcript chunks only confirm the already-selected active run.
- terminal `.finished` / `.error` events only complete the current generation.
- late events from an older generation are ignored for ownership and teardown decisions.

## Boundary contract
`SttCapability.startTranscribe` receives a `SttStartCommand`, not just a request:

- `request: SttTranscriptionRequest`
- `generation: UInt64`

The `generation` is an internal lifecycle marker. It is not a business identifier and should not leak into UI state.

## Why this exists
Concrete STT engines are asynchronous and can deliver callbacks late or out of order. We do not want each provider to reinvent session semantics.

So the split is:
- `SttCapability` handles provider-specific runtime concerns and local stale-callback guards.
- `SttSession` handles capability-agnostic run ownership and event filtering.

This keeps the state machine consistent across providers.

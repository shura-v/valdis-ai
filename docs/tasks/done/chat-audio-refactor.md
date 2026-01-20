# Chat audio refactor

- [x] Define explicit ChatAudioFeature lifecycle enum: idle, starting (was preparing), recording, stopping, failed
- [x] Move microphone status message into MicrophoneStatus enum instead of a separate field
- [x] Rename isSttSuppressedWhileTtsSpeaking to isSuppressed
- [x] Collapse recording flags into the lifecycle enum + derived computed properties (single source of truth; intent is the deliberate exception)
- [x] Document key lifecycle transitions (action → state) to keep reducer changes safe

## Current lifecycle transitions (implicit)

**Legend (current)**
- Idle: `lifecycle == .idle`
- Starting: `lifecycle == .starting`
- Recording: `lifecycle == .recording`
- Stopping: `lifecycle == .stopping`
- Failed: `lifecycle == .failed(...)`

### Action → transition
- `recordButtonTapped` (valid state) → Starting (sets intent, `lifecycle = .starting`)
- `appDidBecomeActive` (resume path) → Starting (same as record tap)
- `restartTranscriptionForKeyChange` → Starting (new `pendingStartID`, cancels previous)
- `transcriptionEvent(.started)` → Recording
- `transcriptionEvent(.finished)` → Idle
- `stopTapped` → Stopping (clears intent/IDs, ends transcription, then `.stopCompleted` → Idle)
- `stopCompleted` → Idle
- `stopRecordingForInvalidState` → Stopping (clears intent/IDs immediately; end runs async, then `.stopCompleted` → Idle)
- `transcriptionEvent(.error)` → Failed (clears intent/IDs, `lifecycle = .failed`)

### Notes
- App lifecycle: `appWillResignActive` does not stop recording.
- “Stopping” is still async: `stopRecordingForInvalidState` enters Stopping while `endTranscription` completes.
- Suppression (`pauseForPlayback`/`resumeForPlayback`) does not change lifecycle; it only gates audio buffers.
- Mic availability is observed only after `.transcriptionEvent(.started)` (we intentionally do not watch availability while idle).

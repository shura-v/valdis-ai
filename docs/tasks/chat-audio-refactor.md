# Chat audio refactor

- [ ] Define explicit ChatAudioFeature lifecycle enum: idle, starting (was preparing), recording, stopping, failed
- [ ] Move microphone status message into MicrophoneStatus enum instead of a separate field
- [ ] Rename isSttSuppressedWhileTtsSpeaking to isSuppressed
- [ ] Collapse recording flags into the lifecycle enum + derived computed properties (single source of truth)
- [ ] Document key lifecycle transitions (action → state) to keep reducer changes safe

## Current lifecycle transitions (implicit)

**Legend**
- Idle: `recording.intentID == nil`, `isPreparing == false`
- Starting: `isPreparing == true`, `recording.intentID != nil`, `pendingStartID == transcriptionID`
- Recording: `recording.intentID != nil`, `isPreparing == false`, `pendingStartID == nil`
- Stopping: in-flight stop while effects complete (not encoded; currently split)
- Failed: `error != nil`, IDs cleared, `isPreparing == false`

### Action → transition
- `recordButtonTapped` (valid state) → Starting (sets intent, `isPreparing = true`, `pendingStartID`)
- `appDidBecomeActive` (resume path) → Starting (same as record tap)
- `restartTranscriptionForKeyChange` → Starting (new `pendingStartID`, cancels previous)
- `transcriptionEvent(.started)` → Recording (clears `isPreparing`, `pendingStartID`)
- `transcriptionEvent(.finished)` → Idle (clears intent/IDs, `isPreparing = false`)
- `stopTapped` → Stopping (sets `isPreparing = true`, clears intent/IDs, fires end, then `.stopCompleted` → Idle)
- `stopCompleted` → Idle (`isPreparing = false`)
- `stopRecordingForLifecycle` → Idle (clears intent/IDs immediately; end runs async)
- `stopRecordingForInvalidState` → Idle (clears intent/IDs immediately; end runs async)
- `transcriptionEvent(.error)` → Failed (clears intent/IDs, `error` set)

### Notes
- “Stopping” is inconsistent today: `stopTapped` marks `isPreparing = true`, while lifecycle/invalid-state stops jump straight to Idle even though `endTranscription` is still running.
- Suppression (`pauseForPlayback`/`resumeForPlayback`) does not change lifecycle; it only gates audio buffers.

## Audio Pause/Resume Test Plan

1. **WhisperSttCapability tests**
   - [x] Start a transcription, call `pauseTranscribe`/`resumeTranscribe`, and assert the mock `WhisperTranscriberClient` receives matching pause/resume calls.
   - [x] Attempt to pause/resume with an unknown transcription ID and expect `.transcriptionNotFound`.
   - [x] Resume after a pause and emit a transcript to ensure events continue flowing post-resume.

2. **SttSession actor tests**
   - [x] Use a fake `SttCapability` that records pause/resume invocations; verify `SttSession` forwards calls only when the active transcription matches.
   - [x] Ensure duplicates or mismatched IDs surface the capability error instead of silently succeeding.

3. **CapabilitySessionRegistry integration**
   - [x] Spin up the registry with a stub STT session, call `withSttSession` to pause/resume while the session stays connected, and assert the registry neither tears down nor recreates the connection.

4. **ChatAudioFeature reducer tests**
   - [ ] When `state.recording.isRecording == true`, `.pauseForPlayback` should set `isPausedForPlayback` and enqueue the STT pause effect (verify via `TestStore`/dependency expectations).
   - [ ] `.resumeForPlayback` should clear the flag and call STT resume only if we are still recording; no effect when idle or when the transcription ID is missing.
   - [ ] Stopping/cancelling recording should clear `isPausedForPlayback`.

5. **ChatRootFeature ↔ ChatSpeechFeature wiring**
   - [x] Validate that `ChatSpeechFeature.Action.ttsEvent(.started)` triggers `.audio(.pauseForPlayback)` only in audio interaction mode.
   - [x] `.playbackFinished`, `.playbackFailed`, and `.stop` must dispatch `.audio(.resumeForPlayback)`; repeated events should not enqueue duplicate pauses/resumes.

6. **End-to-end smoke**
   - [ ] Integration/UI test with mocked TTS and STT to confirm the pause flag flips during playback, resumes afterward, and the audio banner hides while TTS is speaking.

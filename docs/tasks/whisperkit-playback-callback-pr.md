# WhisperKit Playback Callback PR Draft

`TTSKit` currently exposes generation-time audio via `SpeechCallback`, which is great for streaming UX but not sufficient for features that need to stay synchronized with actual playback.

For example, playback-reactive visualizers or lip sync can drift because audio chunks may be generated and queued ahead of real output.

It would be useful to expose an optional playback-aligned callback from `AudioOutput` that fires from the actual playback path and provides the chunk being played, rather than the chunk being generated or enqueued.

As a bonus, the test path can now suppress audible playback, which makes playback-callback integration tests much less surprising.

Short summary:

`Add an optional playback-aligned callback to AudioOutput so clients can react to audio at actual output time, not generation time.`

# WhisperKit runtime notes

This captures how WhisperKit behaves on its own, without app-specific plumbing.

- **Permission (`AudioProcessor.requestRecordPermission()`)** should be checked first. If denied, bail before loading/downloading a model so the user isn’t forced to wait.
- **Preparation (`WhisperKit(config)`)** loads (and downloads if needed) the model, tokenizer, encoder/decoder, and audio pipeline. It does not start the microphone. Calling `prepare` again replaces the runtime with a new instance; you can reuse an existing runtime if the config (model/language) has not changed.
- **Streaming (`AudioStreamTranscriber.startStreamTranscription()`)** creates a new stream with empty state (`confirmedSegments`, `unconfirmedSegments`, `currentText`). On every state change WhisperKit provides the full current snapshot so callers can emit partial/final transcript events.
- **Stopping (`stopStreamTranscription()`)** shuts down the audio tap and finalizes the stream, after which you should discard that transcriber and create a new one for the next start.
- **Reset** is just recreating the runtime/stream; there is no extra “flush” API. Starting a new stream gives you a clean buffer automatically.

### Stream completion flow
- **What WhisperKit emits:** While running, state changes can produce `.partial` snapshots. When the transcriber stops its internal recording loop, WhisperKit emits a single `.final` snapshot reflecting all text/segments accumulated so far. The `.final` is real Whisper output, not synthesized by our code.
- **What we add:** After WhisperKit’s last state, we send a synthetic `.finished` event when the stream context is torn down. This is the marker listeners use to know the stream is over and to release resources.
- **When stop is called:** Calling `stopStreamTranscription()` triggers the final state transition inside WhisperKit, which yields the `.final` snapshot. Only after that do we emit `.finished` during context teardown.
- **When reset is called:** `reset()` routes through the same stop path, so it still delivers WhisperKit’s `.final` (if any) followed by the synthetic `.finished`, then discards the runtime.
- **Starting a new stream:** Every start creates a brand-new `AudioStreamTranscriber` (fresh state). The new stream only begins after the previous context is torn down; there is no reuse of a stopped transcriber.

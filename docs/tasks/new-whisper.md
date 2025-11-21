# Whisper stream reuse plan

Context: to cut down on crashes and latency from rebuilding `AudioStreamTranscriber` each time, keep a single transcriber alive while the mic UI is active (button on), instead of creating a fresh instance per segment. Tests remain unchanged for now.

## Desired flow
- Permission check stays first (`AudioProcessor.requestRecordPermission()`), before any prep.
- Prepare WhisperKit runtime once per model/lang change; reuse it across streams.
- Create `AudioStreamTranscriber` once when mic turns on; keep it alive until the UI leaves audio mode or explicit teardown (cancel/stop/teardown).
- While the transcriber is alive:
  - Start stream (if not already recording) on mic start.
  - Stop stream on auto-commit/stop, but **do not deallocate the transcriber**; allow a new `startStreamTranscription()` on the same instance.
  - Resume on next start without recreating the transcriber or re-preparing the runtime, unless model/lang changes.
- Track the last delivered confirmed segment ID across restarts and filter snapshots to exclude prior segments so text doesn’t duplicate when reusing the transcriber.
- Provide a helper for timeout restarts (`stop` + `start` bundled) so restart paths don’t duplicate teardown/start logic.
- Teardown (UI disappears, session disconnects, capability change) should still stop any running stream and then dispose the transcriber/runtime.

## Open points
- Verify WhisperKit supports repeated `startStreamTranscription`/`stopStreamTranscription` on the same instance without leaking taps or missing `.final`.
- Ensure `contexts`/continuations are managed per start/stop even if the transcriber is reused.
- Keep logging for final snapshots to detect truncated finishes during reuse.

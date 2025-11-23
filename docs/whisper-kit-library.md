# WhisperKit runtime notes

This captures how WhisperKit behaves on its own, without app-specific plumbing.

- **Permission (`AudioProcessor.requestRecordPermission()`)** should be checked first. If denied, bail before loading/downloading a model so the user isn’t forced to wait.
- **Preparation (`WhisperKit(config)`)** loads (and downloads if needed) the model, tokenizer, encoder/decoder, and audio pipeline. It does not start the microphone. Calling `prepare` again replaces the runtime with a new instance; you can reuse an existing runtime if the config (model/language) has not changed.
- **Streaming (`AudioStreamTranscriber.startStreamTranscription()`)** creates a new stream with empty state, captures microphone audio, и теперь отдаёт только готовые чанки после паузы: мы не пересылаем каждый WhisperKit snapshot, а сами решаем, когда накопленный буфер можно транскрибировать и отдать наружу.
- **Stopping (`stopStreamTranscription()`)** is a pure teardown. Per the voice-input spec a manual stop is treated as “cancel the unfinished utterance,” so we intentionally skip flushing any pending buffer that has not cleared the internal silence window yet. The stream simply shuts down and emits `.finished`, leaving the unsent samples on the floor.
- **Start watchdog.** Только один стрим может жить одновременно, поэтому мы ставим единичный watchdog на запуск: если в течение ≈7 с не приходит ни одного сэмпла, транскрайбер шлёт `.error("Microphone input produced no audio.")`, гасит микрофон и завершает поток, чтобы UI не зависал в состоянии подготовки.
- **Reset** is just recreating the runtime/stream; there is no extra “flush” API. Starting a new stream gives you a clean buffer automatically.

### Stream completion flow
- **What WhisperKit emits:** Our local transcriber no longer relays every state snapshot. Instead it buffers audio while the user is speaking, waits for ~1.5 s of silence, runs a single `transcribeAudioSamples` call for that chunk, and emits exactly one transcript text event per utterance.
- **What we add:** After each chunk we immediately emit a `.finished` transcription event when the transcriber tears down so callers can drop resources; there are no `.partial/.final` distinctions anymore.
- **When stop is called:** Calling `stopStreamTranscription()` does **not** flush pending audio. Any speech that has not yet satisfied the silence delay is discarded by design so that manual stops behave as a hard cancel instead of emitting truncated half-words.
- **When reset is called:** `reset()` проходит через тот же teardown-путь: мы добиваем текущий chunk, отправляем `.snapshot` + `.finished` если он уже прошёл silence gate, и только потом пересоздаём runtime; если chunk ещё не подтверждён, он игнорируется.
- **Starting a new stream:** Every start creates a brand-new `AudioStreamTranscriber` (fresh state). The new stream only begins after the previous context is torn down; there is no reuse of a stopped transcriber.

### Warmup/started semantics
- WhisperKit used to require a one-second warmup, but we drop that delay — `LiveAudioStreamTranscriber` emits `.started` as soon as the first audio samples arrive so the UI leaves the preparing state immediately.
- `.started` remains UI-only. `WhisperTranscriberRuntime.stopRecording()` always tears down the transcriber regardless of `.started` so short taps still release the microphone instantly.

### Error handling
- Любая ошибка во время live-транскрайба сразу же стопает `AudioProcessor.stopRecording()`, сбрасывает буферы и только потом отправляет `.error`, поэтому системный индикатор микрофона гаснет синхронно с ошибкой.
- После `.error` capability всегда получает финальный `.finished`, так что UI и capability teardown не висят в подвешенном состоянии.

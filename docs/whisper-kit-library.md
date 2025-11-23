# WhisperKit runtime notes

This captures how WhisperKit behaves on its own, without app-specific plumbing.

- **Permission (`AudioProcessor.requestRecordPermission()`)** should be checked first. If denied, bail before loading/downloading a model so the user isn’t forced to wait.
- **Preparation (`WhisperKit(config)`)** loads (and downloads if needed) the model, tokenizer, encoder/decoder, and audio pipeline. It does not start the microphone. Calling `prepare` again replaces the runtime with a new instance; you can reuse an existing runtime if the config (model/language) has not changed.
- **Streaming (`AudioStreamTranscriber.startStreamTranscription()`)** creates a new stream with empty state, captures microphone audio, и теперь отдаёт только готовые чанки после паузы: мы не пересылаем каждый WhisperKit snapshot, а сами решаем, когда накопленный буфер можно транскрибировать и отдать наружу.
- **Stopping (`stopStreamTranscription()`)** shuts down the audio tap and finalizes the stream, after which you should discard that transcriber and create a new one for the next start.
- **Reset** is just recreating the runtime/stream; there is no extra “flush” API. Starting a new stream gives you a clean buffer automatically.

### Stream completion flow
- **What WhisperKit emits:** Our local transcriber no longer relays every state snapshot. Instead it buffers audio while the user is speaking, waits for ~1.5 s of silence, runs a single `transcribeAudioSamples` call for that chunk, and emits exactly one transcript text event per utterance.
- **What we add:** After each chunk we immediately emit a `.finished` transcription event when the transcriber tears down so callers can drop resources; there are no `.partial/.final` distinctions anymore.
- **When stop is called:** Calling `stopStreamTranscription()` flushes whatever audio is pending, emits the last transcript text, and then sends `.finished` once cleanup completes.
- **When reset is called:** `reset()` проходит через тот же flush-путь: мы добиваем текущий chunk, отправляем `.snapshot` + `.finished` и только потом пересоздаём runtime.
- **Starting a new stream:** Every start creates a brand-new `AudioStreamTranscriber` (fresh state). The new stream only begins after the previous context is torn down; there is no reuse of a stopped transcriber.

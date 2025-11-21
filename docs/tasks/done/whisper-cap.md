# Whisper capability streaming plan

## Контекст
- Whisper STT capability транслирует `SttSessionEvent.transcription` и реализует `startTranscribe`/`endTranscribe`, ретранслируя WhisperKit поток через capability-сессию.
- Голосовой чат (`ChatAudioFeature`) ходит только через `CapabilitySessionsClient.withSttSession`, подписывается на `SttSession.events()` и не держит прямой зависимости от `WhisperTranscriberClient`.
- Основной долг — держать поверхность транскриптора только внутри capability и закрыть устаревшую обвязку.

## Цель инкремента
Добавить полноценный поток транскрипций в STT capability и `SttSession`, оставив UX неизменным, но убрав прямую зависимость `ChatAudioFeature` от локального `WhisperTranscriberClient`.

## Вне области
- Любые изменения UI/UX ChatAudio (новые режимы, review UI).
- Миграция TTS / LLM capability.
- Переосмысление SetupAggregator или capability выбора моделей — только используем текущие данные.

## План
1. **Расширение контракта событий.** ✅
    - `SttSessionEvent` теперь содержит `.transcription(SttTranscriptionStreamEvent)`; документация и тесты обновлены, буфер `SessionPolicy.eventBufferLimit` сохраняется для всего стрима.
2. **Реализация стриминга в `WhisperSttCapability`.** ✅
    - Capability использует живой `WhisperTranscriberClient`, чтобы по `startTranscribe` подготовить модель (из `STTParams.modelID`/`fallbackModelID`, языка), стартовать WhisperKit и ретранслировать `TranscriptionEvent` в `emit`.
    - Следит за единственным активным `transcriptionID`, отказывает в повторных `start` до завершения, `endTranscribe` вызывает `stopRecording`, а ошибки Whisper (`microphonePermissionDenied`, `unsupportedSampleRate`, etc.) транслируются через `.error` с деталями `providerId`+`transcriptionId`.
3. **Обновление `SttSession`.** ✅
    - Актор теперь ведёт `activeTranscriptions`: добавляет `transcriptionID` при `startTranscribe`, удаляет на `.finished`/`.error`, и гарантированно вызывает `capability.endTranscribe` при `endTranscribe` или `teardown`, чтобы Whisper рантайм останавливался даже при аварийном завершении.
    - Подписчики продолжают получать `SttSessionEvent.transcription` через существующий `AsyncStream`, а тесты покрывают, что завершившиеся транскрипции не трогаются повторно при отмене сессии.
4. **Интеграция в `ChatAudioFeature`.** ✅
    - Заменить прямые вызовы `whisperTranscriber` на работу через `capabilitySessions.withSttSession`: 
        * `recordButtonTapped` → `withSttSession` + `startTranscribe`.
        * Эффект чтения транскрипций подписывается на `SttSession.events()` и фильтрует связанный `transcriptionID`.
        * `stop/cancel` → `endTranscribe`.
    - Локальный `WhisperTranscriberClient` остаётся как runtime для capability (можно инжектить его туда), но UI больше не зависит от него.
    - Тесты `ChatAudioFeature` переводим на моки `SttSession`/`CapabilitySessionsClient`.
    - **Чеклист перед продолжением:**
        1. Завершить перепрошивку редьюсера: убедиться, что все ветки (`stop`, `cancel`, автокоммит, рестарты) снимают/ставят `activeTranscriptionID`, зовут `endTranscribe`, сбрасывают состояние на `.transcription(.finished/.error)`.
        2. Переписать эффект `startRecording` под новый поток (`SttSession.events`) и убрать остатки конфигурации `WhisperTranscriber` (permission, skipPrepare и т.д.) — события должны приходить только через capability.
        3. Обновить `ChatAudioFeatureTests`: заменить зависимость на `CapabilitySessionsClient.withSttSession` + `SttSession` harness, переписать сценарии на новые события `SttSessionEvent.transcription`, прогнать `swift test --filter ChatAudioFeatureTests`.
5. **Чистка и документация.** ✅
    - Сузили поверхность `WhisperTranscriberClient`: он больше не прокидывается через AppDependencies и живёт только внутри Whisper capability.
    - Обновили `docs/tasks/whisper-kit.md` и changelog; отдельные архитектурные заметки остаются без изменений.
    - Проверить, что `CapabilitySessionsClient` документация и клиенты (`SetupSessionsClient`) учитывают новые события, и нет мёртвых API.

## Проверки
- `SttSessionTests` и новые тесты для capability покрывают happy-path, ошибки, отмену, повторный старт после `.finished`.
- `ChatAudioFeatureTests` гарантируют, что редьюсер реагирует на новые `SttSessionEvent` и не обращается к WhisperKit напрямую.
- Логи (`Logger(label: "Capabilities.WhisperSttCapability")`) отражают начало/конец каждого транскрипта и ошибки, без упоминания «Valdis».

# WhisperKit integration for Chat audio

## Контекст
- `ChatInterfaceView` уже умеет переключаться в режим `ChatAudioInteraction`, но там пока только заглушка без реальной записи или расшифровки.
- Whisper уже встроен как STT capability (`WhisperSttCapability`) и участвует в setup-потоках через `SetupAggregator`, однако эта агрегация используется только экраном Setup Health.
- Новый голосовой ввод должен держаться на тех же источниках правды: активная STT-сессия (`CapabilitySessionRegistry` → `CapabilitySessionsClient`) и готовность pipeline (`CapabilityStore` + setup health snapshot), чтобы UI не дублировал проверки.
- По названию и контракту `SetupAggregator` уже вышел за рамки чисто health чеков, поэтому перед расширением нужно расширить его применение.

## Цели
- Дать пользователю рабочий режим аудио-ввода в чате: запись, live transcription через WhisperKit и отправка результата как сообщения.
- Переиспользовать `CapabilitySessionRegistry` для того, чтобы брать активную Whisper/STT сессию и её provider/metainfo (модель, статус соединения).
- Ресайклить агрегацию setup-сущностей, подписав чат на `SetupAggregator.Snapshot`, чтобы UI всегда знает что ещё не сконфигурировано.
- Обеспечить UX-охранники (ошибки / CTA «сходи в Setup»), если `.stt` канал в снапшоте не `ok`.

## План работ

### 1. SetupAggregator базовый слой ✅
- Держать тип, файл и клиент в актуальном состоянии: `Valdis/Features/Setup/Health/SetupAggregator.swift`, `Valdis/Core/Dependencies/SetupAggregatorClient.swift`, DI-ключи, вызовы в `ValdisApp`, `SetupHealthCheckFeature`, тестовые харнесы.
- Сигнатуры (`Snapshot`, `CapabilityChannels`, `ChannelStatus`) и публичный API остаются прежними, чтобы потребителям не пришлось переписывать бизнес-логику.
- Обновлять `docs/CHANGELOG.md` и документацию/README, чтобы везде фигурировало текущее название.

### 2. WhisperKit runtime client ✅
- Добавить новый dependency (`WhisperTranscriberClient` или аналог) в `Valdis/Core/Dependencies`: обёртка над WhisperKit + `AVAudioEngine` (или `AVAudioSession` на iOS) с операциями `prepare(modelID:)`, `startRecording()`, `stopRecording()`, `reset()`.
- В live-реализации внутри создать actor, который:
  - Инициализирует WhisperKit с выбранным вариантом модели (берём из `SessionState.inventory`, fallback — `STTModelSupport.defaultModel`).
  - Управляет микрофонными правами + `AVAudioEngine`, собирает PCM буферы и скармливает их в WhisperKit streaming API (см. `WhisperTranscriber` / `WhisperContext` из пакета).
  - Возвращает steams `AsyncStream<TranscriptionEvent>` с промежуточным текстом и итогом.
- В тестовой реализации — полностью детерминированные `AsyncStream`ы, чтобы можно было сценарно проверять reducer.

### 3. ChatAudioTranscriptionFeature (TCA) ✅
- Добавить новый редьюсер (например `ChatAudioFeature`) и подключить его к состоянию/действиям через `ValdisApp` (а не напрямую внутри `ChatRootFeature`), чтобы зависимость конфигурировалась на уровне точки входа.
  - `State`: `mode`, `permissionStatus`, `sttSnapshot` (из `SetupAggregator.Snapshot`), `sessionState` (из `.observe(.stt)`), `transcript`, `segments`, `isRecording`, `error`, `lastModelID`, `shouldAutoSend`.
  - `Action`: `.onAppear`, `.onDisappear`, `.setupSnapshotUpdated`, `.sttSessionUpdated(SessionState)`, `.recordButtonTapped`, `.stopTapped`, `.cancelTapped`, `.transcriptionEvent(TranscriptionEvent)`, `.commitTranscript`, `.delegate(.sendMessage(String))`.
- Эффекты:
  - При appear → подписка на `setupAggregator.subscribe()` и `capabilitySessions.observe(.stt)` (CancelID для каждой).
  - На `.recordButtonTapped` проверяем, что snapshot `.stt` == `.ok`, и что `sessionState.phase == .connected`; если нет — выставляем ошибку.
  - Берём provider/model: `SessionState.inventory` → `CapabilityInventoryItem.sttModel` + `CapabilityStore.State.Entry.selection.resourceID`. Передаём модель в `WhisperTranscriberClient.prepare`.
  - `WhisperTranscriberClient.start()` возвращает поток событий (partial/final) в live-режиме. Мы держим запись активной, пока WhisperKit стримит сегменты, отслеживаем паузу завершения и итоговый сегмент сразу отправляем в чат.
  - Язык для распознавания берём из текущих настроек TTS (тот же код/locale, что и выбранный голос); на этом этапе отдельного языка для STT не делаем.
  - `.commitTranscript` вызывается автоматически при финальном событии и сразу отправляет текст через делегат `ChatConversationFeature` без дополнительного подтверждения (мануальный retry/stop остаётся для ошибок).
  - `.cancelTapped` дергает `transcriber.reset()` и чистит state.
- Guardrails: если `sessionState.provider?.kind != .whisper`, показываем отдельный экран “Unsupported STT provider”; если `setupSnapshot.channels[.stt].resource != .ok`, выводим CTA «Configure in Setup».

### 4. UI интеграция
- В `ChatInterfaceTCARenderer.audioInteractionView` заменить статичный `ChatAudioInteractionControlsView` на вью от нового стора (`store.scope(state:\.audio, action:\.audio)`).
  - View показывает два состояния: `preflight` (подсказки + кнопка «Start recording») и `recording` (waveform + таймер + кнопки стоп/мьют). Review экран и ручные кнопки отправки откладываем — текущая итерация всегда авто-отправляет финальный сегмент Whisper.
  - Добавить статусный бейдж «Need setup» если snapshot `.stt` не готов (тогда запись недоступна).
  - Кнопка «Open Setup» ведёт в Setup Tabs с активной STT вкладкой, используя данные `SetupAggregator` чтобы подсветить конкретную причину (нет модели, не выбран провайдер и т.д.).
  - При отправке возвращаемся в `.text` режим (поддержать существующий `@Binding var interaction` путь).
  - Вёрстку подогнать под текущий `ChatAudioInteractionControlsView` стиль, без лишних наворотов, но добавить `logger` для действий (через `Logger(label: "Chat.Audio")`).

### 5. Тесты и документация
- Обновить/дополнить `SetupHealthCheckFeatureTests` → `SetupAggregator` и добавить отдельные тесты на новый редьюсер: happy path, ошибки снапшота, отсутствие сессии, cancel/reset.
- Добавить UI snapshot/unit-tests по возможности (минимум — reducer и зависимостей).
- Обновить `docs/CHANGELOG.md` и добавить заметки в `docs/architecture.md` про новое место использования `SetupAggregator`.
- Зафиксировать manual test checklist для аудио в `docs/tests.md` (микрофон разрешён, snapshot ok, transcript уходит в диалог).

-### 6. Follow-up: silence auto-commit & special tokens (WIP)
- [x] **WhisperKit streaming behaviour.** Пакет отдаёт `.partial` пока `AudioStreamTranscriber` активен и только `.final`, когда поток остановлен. Чтобы фразы автосабмитились без ручного стопа, но микрофон визуально оставался «включённым»:
  1. В `ChatAudioFeature` держим таймер молчания (1‑2 сек) после каждого `.partial/.final`.
  2. Когда таймер срабатывает, **внутри** клиента делаем `stopRecording()` → WhisperKit отдаёт `.final`/`.finished`, сразу же запускаем `startRecording()` заново (без повторного `prepare`), а `state.isRecording`/UI не трогаем — для пользователя микрофон не мигнет.
  3. Таймер по истечении отправляет `.autoCommitFired` → `.commitTranscript`, затем слушаем следующую фразу.
- [x] **Special tokens.** WhisperKit возвращает строки с `<|startoftranscript|>`, `<|0.00|>` и т.д. Нужно фильтровать их аналогично `skipSpecialTokens` в CLI: перед формированием `TranscriptionEvent.Snapshot` отбрасываем токены ≥ `tokenizer.specialTokens.specialTokenBegin` (можно добавив флаг в `WhisperTranscriberRuntime.handleStateChange`). Тогда в чат уйдёт только чистый текст.

### STT session events (обновлено)
- Поток `SttSession.events()` теперь помимо `connected/disconnected/error/modelSupportResponse` отдаёт
  `SttSessionEvent.transcription(SttTranscriptionStreamEvent)`, где содержится `transcriptionID` и сам
  `TranscriptionEvent` (`partial`/`final`/`error`/`finished`). Это тот же `AsyncStream` с буферизацией
  `.bufferingOldest(SessionPolicy.eventBufferLimit)`, так что UI-фичи (ChatAudio, Setup и т.д.) получают
  WhisperKit стрим исключительно через capability-сессию без обхода `CapabilitySessionsClient`.

## Открытые вопросы
- Решено: WhisperKit работает в live stream режиме — ловим финальное событие, автоматически отправляем текст, язык берём из настроек TTS.
- Решено: аудио режим должен работать и на macOS, и на iOS.

## Зависимости/риски
- Управление `AVAudioSession`/микрофонными правами (особенно на macOS, где нужна `NSSpeechRecognitionUsageDescription` и `NSTemporaryExceptionAllowsInsecureHTTPLoads` уже настроены/нет?).
- Whisper модели весят много: пока опираемся на то, что setup обеспечил выбор и загрузку — надо убедиться в UX (если модели нет, сообщаем и отправляем в Setup).
- Следить за Sendable/actor правилами: `WhisperTranscriberClient` должен быть Sendable, `AVAudioEngine` хранить внутри MainActor/объекта-актора, чтобы не гонять UI поток.


### Whisper STT language support 📌
- WhisperKit уже хранит словарь `WhisperKit.Constants.languages` (112 записей), где ключ — читаемое название ("english", "russian" и т.д.), а значение — ISO код (`"en"`, `"ru"`). CLI валидирует `--language` именно против этого списка.
- Tokenizer умеет превращать `<|{code}|>` в ID, поэтому мы можем пробрасывать выбранный язык сразу в `DecodingOptions.language`; это даст фиксированную локаль вместо auto-detect.
- План: вывести список языков в STT setup и сохранять выбор в `CapabilityStore.State.Entry.params` (например, `{ "languageCode": "ru" }`). `ChatAudioFeature` при `startRecording` читает код и передаёт в `WhisperTranscriberClient.Configuration(languageCode:)`.
- Любое изменение кода/модели должно перезапускать стрим: `shouldRestartForSessionChange` уже проверяет `.params`, так что достаточно обновлять params при смене языка.


### Whisper audio lifecycle expectations
- [x] При входе в чат, если пользователь ранее активировал аудио-режим, `ChatAudioFeature` автоматически перезапускает микрофон (без видимых миганий кнопки) — `interaction` остаётся `.audio`, и мы не требуем повторного тапа.
- [x] Таймер молчания только сегментирует фразы: по истечении таймера клиент делает `stopRecording()` → получает `.final` → отправляет текст и тут же вызывает `startRecording(skipPrepare: true)`; кнопки/UI остаются в состоянии `mic on`.
- [x] После каждой финальной фразы пользователь может продолжить говорить без повторного нажатия: мы дропаем WhisperKit стрим и создаём новый прозрачно.
- [x] **STT language selection.** Setup now exposes Whisper's language list, saves the chosen code in `STTParams`, defaults to the system locale, and ChatAudioFeature uses it instead of piggy-backing on TTS.

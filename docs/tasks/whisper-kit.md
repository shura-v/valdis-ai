# WhisperKit integration for Chat audio

## Контекст
- `ChatInterfaceView` уже умеет переключаться в режим `ChatAudioInteraction`, но там пока только заглушка без реальной записи или расшифровки.
- Whisper уже встроен как STT capability (`WhisperSttCapability`) и участвует в setup-потоках через `SetupHealthAggregator`, однако эта агрегация используется только экраном Setup Health.
- Новый голосовой ввод должен держаться на тех же источниках правды: активная STT-сессия (`CapabilitySessionRegistry` → `CapabilitySessionsClient`) и готовность pipeline (`CapabilityStore` + setup health snapshot), чтобы UI не дублировал проверки.
- По названию и контракту `SetupHealthAggregator` уже вышел за рамки чисто health чеков, поэтому перед расширением нужно переименовать его в `SetupAggregator`.

## Цели
- Дать пользователю рабочий режим аудио-ввода в чате: запись, live transcription через WhisperKit и отправка результата как сообщения.
- Переиспользовать `CapabilitySessionRegistry` для того, чтобы брать активную Whisper/STT сессию и её provider/metainfo (модель, статус соединения).
- Ресайклить агрегацию setup-сущностей, подписав чат на `SetupAggregator.Snapshot`, чтобы UI всегда знает что ещё не сконфигурировано.
- Обеспечить UX-охранники (ошибки / CTA «сходи в Setup»), если `.stt` канал в снапшоте не `ok`.

## План работ

### 1. Переименование SetupHealthAggregator → SetupAggregator
- Переименовать тип, файл и клиент: `Valdis/Features/Setup/Health/SetupHealthAggregator.swift`, `Valdis/Core/Dependencies/SetupHealthAggregatorClient.swift`, DI-ключи, вызовы в `ValdisApp`, `SetupHealthCheckFeature`, тестовые харнесы (`SetupHealthCheckFeatureTests`, `HealthAggregatorHarness`).
- Сигнатуры (`Snapshot`, `CapabilityChannels`, `ChannelStatus`) и публичный API остаются прежними, чтобы потребителям не пришлось переписывать бизнес-логику.
- Обновить `docs/CHANGELOG.md` и любые упоминания в документации/README, чтобы не осталось ссылок на старое название.

### 2. WhisperKit runtime client
- Добавить новый dependency (`WhisperTranscriberClient` или аналог) в `Valdis/Core/Dependencies`: обёртка над WhisperKit + `AVAudioEngine` (или `AVAudioSession` на iOS) с операциями `prepare(modelID:)`, `startRecording()`, `stopRecording()`, `transcribe(buffer:)`, `reset()`.
- В live-реализации внутри создать actor, который:
  - Инициализирует WhisperKit с выбранным вариантом модели (берём из `SessionState.inventory`, fallback — `STTModelSupport.defaultModel`).
  - Управляет микрофонными правами + `AVAudioEngine`, собирает PCM буферы и скармливает их в WhisperKit streaming API (см. `WhisperTranscriber` / `WhisperContext` из пакета).
  - Возвращает steams `AsyncStream<TranscriptionEvent>` с промежуточным текстом и итогом.
- В тестовой реализации — полностью детерминированные `AsyncStream`ы, чтобы можно было сценарно проверять reducer.

### 3. ChatAudioTranscriptionFeature (TCA)
- Добавить новый редьюсер (например `ChatAudioFeature`) внутрь `ChatRootFeature.State`/`Action`.
  - `State`: `mode`, `permissionStatus`, `sttSnapshot` (из `SetupAggregator.Snapshot`), `sessionState` (из `.observe(.stt)`), `transcript`, `segments`, `isRecording`, `error`, `lastModelID`, `shouldAutoSend`.
  - `Action`: `.onAppear`, `.onDisappear`, `.setupSnapshotUpdated`, `.sttSessionUpdated(SessionState)`, `.recordButtonTapped`, `.stopTapped`, `.cancelTapped`, `.transcriptionEvent(TranscriptionEvent)`, `.commitTranscript`, `.delegate(.sendMessage(String))`.
- Эффекты:
  - При appear → подписка на `setupAggregator.subscribe()` и `capabilitySessions.observe(.stt)` (CancelID для каждой).
  - На `.recordButtonTapped` проверяем, что snapshot `.stt` == `.ok`, и что `sessionState.phase == .connected`; если нет — выставляем ошибку.
  - Берём provider/model: `SessionState.inventory` → `CapabilityInventoryItem.sttModel` + `CapabilityStore.State.Entry.selection.resourceID`. Передаём модель в `WhisperTranscriberClient.prepare`.
  - `WhisperTranscriberClient.start()` возвращает поток событий (partial/final). Они обновляют `state.transcript` и, когда финал, переводят в `.readyToSend`.
  - `.commitTranscript` вызывает делегат к `ChatConversationFeature` (через `ChatRootFeature.Action` → `.conversation(.sendAudioTranscript(transcript))`) или напрямую кладёт текст в `ChatComposerDraftStore`.
  - `.cancelTapped` дергает `transcriber.reset()` и чистит state.
- Guardrails: если `sessionState.provider?.kind != .whisper`, показать «STT provider не поддерживается»; если `setupSnapshot.channels[.stt].resource != .ok`, выводим CTA «Configure in Setup».

### 4. UI интеграция
- В `ChatInterfaceTCARenderer.audioInteractionView` заменить статичный `ChatAudioInteractionControlsView` на вью от нового стора (`store.scope(state:\.audio, action:\.audio)`).
  - View показывает три состояния: `preflight` (подсказки + кнопка «Start recording»), `recording` (waveform + таймер + кнопки стоп/мьют), `review` (поле с текстом, кнопки «Send as text» / «Retry» / «Cancel»).
  - Добавить статусный бейдж «Need setup» если snapshot `.stt` не готов (тогда запись недоступна).
  - При отправке возвращаемся в `.text` режим (поддержать существующий `@Binding var interaction` путь).
  - Вёрстку подогнать под текущий `ChatAudioInteractionControlsView` стиль, без лишних наворотов, но добавить `logger` для действий (через `Logger(label: "Chat.Audio")`).

### 5. Тесты и документация
- Обновить/дополнить `SetupHealthCheckFeatureTests` → `SetupAggregator` и добавить отдельные тесты на новый редьюсер: happy path, ошибки снапшота, отсутствие сессии, cancel/reset.
- Добавить UI snapshot/unit-tests по возможности (минимум — reducer и зависимостей).
- Обновить `docs/CHANGELOG.md` и добавить заметки в `docs/architecture.md` про новое место использования `SetupAggregator`.
- Зафиксировать manual test checklist для аудио в `docs/tests.md` (микрофон разрешён, snapshot ok, transcript уходит в диалог).

## Открытые вопросы
- Нужно ли отправлять транскрибированный текст сразу после завершения или давать пользователю редактировать (по плану — показываем и ждём подтверждения, но можно уточнить)?
- Как поступать, если активный STT provider ≠ Whisper (например серверный STT): запрещаем запись или fallback к серверу?
- Нужна ли поддержка фоновых загрузок модели прямо из чата (сейчас они живут в setup)?
- На каких платформах должен работать аудио режим (только macOS, или iOS тоже)?

## Зависимости/риски
- Управление `AVAudioSession`/микрофонными правами (особенно на macOS, где нужна `NSSpeechRecognitionUsageDescription` и `NSTemporaryExceptionAllowsInsecureHTTPLoads` уже настроены/нет?).
- Whisper модели весят много: пока опираемся на то, что setup обеспечил выбор и загрузку — надо убедиться в UX (если модели нет, сообщаем и отправляем в Setup).
- Следить за Sendable/actor правилами: `WhisperTranscriberClient` должен быть Sendable, `AVAudioEngine` хранить внутри MainActor/объекта-актора, чтобы не гонять UI поток.

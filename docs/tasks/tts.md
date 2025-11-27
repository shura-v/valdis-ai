% TTS integration plan

# TTS integration for Chat responses

## Контекст
- Whisper (STT) уже встроен в `ChatAudioFeature`, автокоммит + автозапуск работают.
- TTS используется только на Setup экранах; чат пока не умеет автоматически зачитывать пользовательские голосовые/LLM ответы.
- Провайдеры TTS уже присутствуют в `CapabilitySessionRegistry` (`.tts` capability), список голосов хранится в `SessionState.inventory`.
- Автовоспроизведение TTS ограничиваем аудио-режимом чата; в текстовом режиме озвучивание не стартует само.
- Пользовательские транскрипты/сообщения не озвучиваем (ни автоматически, ни в фоне).

## Цели
- Давать пользователю возможность сразу слушать сообщения (как свои распознанные голосовые заметки, так и ответы LLM) через единый TTS pipeline.
- Не дублировать state-management: TTS должен быть сервисом/клиентом, а orchestration сосредоточен в `ChatRootFeature`.
- Поддерживать macOS/iOS (AVAudioSession/AVSpeechSynthesizer или аналог) и держать API тестопригодным (как у Whisper).

## План

### 1. TextToSpeechClient dependency
- Добавить новый dependency (`TextToSpeechClient`) в `Valdis/Core/Dependencies` с операциями:
  - `prepare(providerID:voiceID:)` — подгоняет выбранный голос/модель (берём из `.tts` Selection + `CapabilityStore`).
  - `speak(text:)` — возвращает `AsyncStream<TtsEvent>` (старт/partial/progress/finished) или просто fire-and-forget (если TTS API стримит внутри).
  - `stop()` и `reset()` — останавливают текущую озвучку / полностью перезапускают движок.
- Live-реализация:
  - Работает через `.tts` capability/session (`CapabilitySessionsClient` → `TtsSession`), без прямого AVSpeechSynthesizer на клиенте; провайдер под капотом (AppleTtsCapability) уже использует AVFoundation.
  - Хранить состояние в акторе (аналог Whisper runtime), соблюдать Sendable/async правила.
- Test-реализация: детерминированные события или noop, чтобы ChatSpeechFeature можно было тестировать.

### 2. ChatSpeechFeature (TCA)
- Новый редьюсер (например, `ChatSpeechFeature`), живущий рядом с `ChatAudioFeature`.
  - `State`: текущий TTS статус (`idle`/`preparing`/`speaking`), выбранный голос, очередь сообщений (если нужно), ошибки.
  - `Action`: `.playResponse(String)`, `.stop`, `.ttsEvent(TtsEvent)`, `.setVoice(...)`.
- Эффекты:
  - Subscribe на `CapabilitySessionsClient.observe(.tts)` / `SetupAggregator` — аналогично Whisper, чтобы знать, готов ли TTS канал.
  - При `.play...` — подготовить `TextToSpeechClient`, позвать `speak(text:)`, реагировать на событии `.finished` / `.error`.
  - `.stop` — дергать `textToSpeech.stop()`, сбрасывать state.
- Разместить редьюсер в `ChatRootFeature` (как child), action пробрасывать через `.speech(...)`.

### 3. Wiring из ChatAudio/ChatConversation
- Пользовательские сообщения не озвучиваем.
- В `ChatConversationFeature` после финального ответа `.responseCompleted` — посылать `.speech(.playResponse(text))` **только в аудио-режиме**, чтобы LLM ответы автоматически зачитывались.
- При смене `RecordingKey` (смена канала/конверсии/языка) гасим текущее TTS воспроизведение, чтобы не тащить голос между контекстами; **не перезапускаем на текущем сообщении**, ждём следующего ответа ассистента или ручного запуска кнопкой у нужного сообщения.
- Добавить конфиг (например, `ChatSettings`) «Автопроизведение TTS» со значением по умолчанию.

### 4. UI hooks (опционально для MVP)
- В `ChatInterfaceView` дополнительный тумблер не нужен: в аудио‑режиме авто‑произведение всегда включено, в текстовом — нет.
- В каждом сообщении ассистента добавить кнопку рядом с copy-to-clipboard: запуск/остановка озвучки конкретного ответа.
- Отображать статус TTS (например, иконку «говорит», кнопку «остановить») рядом с сообщением или в toolbar.

### 5. Воспроизведение: один поток и события
- В capability/provider держать ровно один активный TTS-поток (аналог STT): новый `start` останавливает предыдущий; registry без словарей, `activeId` — только для кнопки-инициатора/логов.
- Добавить события сессии (`synthesisStarted/Finished/Failed`) и ретранслировать их из capability в `TtsSessionEvent`, чтобы `ChatSpeechFeature` знала фактическое состояние воспроизведения, а не полагалась на локальные флаги.
- Добавить отдельный `PlaybackKey` (аналог `RecordingKey`), который включает режим взаимодействия (text/audio), активный чат, выбранный TTS‑канал (провайдер + голос + язык) и текущий `synthesisID`. При любом несоответствии ключа немедленно останавливаем воспроизведение и ждём нового запуска от пользователя или следующего ответа ассистента.

### 5. Тесты
- Юнит-тесты для `ChatSpeechFeature`: happy path (prepare + speak + finished), ошибки микрофона (если нужны), одновременно несколько play/stop.
- Интеграционные тесты: `ChatAudioFeatureTests`/`ChatConversationFeatureTests` убеждаются, что `.delegate(.sendMessage)` -> `.speech(.playUserTranscript)`/`.speech(.playResponse)` отправляется.
- Snapshot/behavior tests для больших цепочек: отправил голос → отправил текст → получил TTS.

## Дальнейшие идеи (после MVP)
- Очередь TTS для нескольких сообщений (если пользователь быстро отправляет голосовые).
- Настройки скорости/тона/голоса в Setup.
- Синхронизация с LLM streaming (озвучивать ответ по мере генерации).

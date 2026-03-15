# AppError migration

## Контекст
- Сейчас ошибки разрознены: `SessionFailure`, `CapabilityError`, `RealtimeErrorPayload`, и прямые `localizedDescription` в UI.
- Нужно централизовать user-facing тексты и коды, не ломая текущий UX.
- Уже заведены `Core/Errors` и `AppError` для realtime websocket цепочки.

## Цель
- Постепенно перевести весь UI и ключевые флоу на `AppError`.
- Убрать строковые эвристики и хранить стабильные коды.

## План миграции (поэтапно)

### Этап 1: Базовая инфраструктура (готово частично)
- [x] Ввести `Core/Errors/` с `AppError`, `AppErrorCode`, `AppErrorContext`, `AppErrorDetails`.
- [x] Подключить websocket ошибки: `ServerBackedWebSocketConnection` → `SessionFailure` → UI.
- [ ] Добавить адаптер `AppError.from(_ capabilityError: CapabilityError, context: AppErrorContext?)`.

### Этап 2: UI точки, где видит пользователь
- [ ] Настройки провайдера (setup): заменить прямые `error.message`/`localizedDescription` на `AppError`.
- [ ] Экран чата: ошибки соединения и отправки → `AppError`.
- [x] Setup health/aggregator: использовать `AppError.summary/recovery`.

### Этап 3: Протоколы и доменные ошибки
- [ ] Заменить `CapabilityError` как transport для UI (оставив его внутри capability).
- [x] Протянуть `AppError` в `SessionFailure`/`RealtimeSessionFailure` там, где это уместно.
- [ ] Убрать строковые эвристики везде, где они остались.

### Этап 4: Коды и тексты
- [ ] Поддерживать список кодов коротким, дробить по боли.
- [ ] Проверить ключевые ошибки: сеть, авторизация, misconfig, realtime handshake.

## Примечания
- Добавлять коды только по мере необходимости.
- Сохранять `underlying`/`debugDetails` для диагностики и логов.

## Остатки: что ещё кидаем не через `AppError`

### Явные migration targets
- `CapabilityError`
  - STT/TTS runtime и feature edges: `WhisperSttCapability`, `SttSession`, `CapabilitySessionRegistry+STT`, `SttCapabilityFactory`, `WhisperTranscriberClient`, `TextToSpeechClient`, `ChatAudioFeature`, `ChatSpeechFeature`, `WhisperSelectionFeature`.
  - Domain/UI transport тоже ещё завязан на `CapabilityError`: `TranscriptionEvent`, `TextToSpeechClient.Event`, `ChatSpeechFeature.Action.playbackFailed`.
- `ProviderError`
  - Ещё живёт вне LLM cleanup и должен быть вытеснен из transport/TTS/provisioning слоёв: `ServerBackedWebSocketConnection`, `CapabilitySessionRegistry+TTS`, `AppleTtsCapability`, `TransportFactory`, `TtsCapabilityFactory`, `CapabilityConnectionRouter`, `ModelProvisioningRouter`, `ChatConversationFeature+Bootstrap`, `ProvisionEvent`.
- Raw `CancellationError`
  - Во многих runtime paths это всё ещё рабочий control-flow, но на внешних/UI границах его надо продолжать конвертировать в `AppError.inference(.cancelled)`: inference runner adjuncts, tool runtime/broker/coordinator, `ServerBackedLlmCapability`, `NearbyPlacesSearchClient`, `CurrentLocationClient`, whisper/setup flows.

### Следующие кандидаты на конвертацию в `AppError`
- Session/transport/domain errors:
  - `TransportError`
  - `CapabilitySessionRegistryError`
  - `InferenceSessionsError`
  - `RealtimeRoutesError`
  - `RealtimeServerError`
- History/attachments:
  - `SyncError` / `HistorySyncError`
  - `AttachmentUploadClientError`
  - `AttachmentDownloadClientError`
  - `AttachmentBinaryResolverError`
  - `AttachmentPayloadEncodingError`
- Conversation/message facets:
  - `LocalMessageFacetError`
  - `LocalConversationsFacetError`
  - `ServerBackedMessageFacetError`
- Setup/UI-specific:
  - `ServerBackedSetupError`
  - `RecordingPreparationError`
  - `AttachmentIngestError`
- Persistence/security:
  - `KeychainError`

### Boundary exceptions, которые не надо тащить глубоко в app layer
- Vapor/server boundary: `Abort`
- Raw framework decode/network inputs, которые допустимы только на границе с немедленной конвертацией:
  - `URLError`
  - `DecodingError`

## Матрица маппинга по namespace

- `provider.*`
  - Используем только для provider-specific setup/contract failures.
  - Сюда относятся: `misconfigured`, `apiKeyMissing`, `invalidBaseURL`, `invalidResponse`, `emptyModelList`, `emptyAssistantContent`, `credentialUnavailable`.
  - Не складываем сюда transport/session/runtime messages вроде `Session disconnected` или `Model list timed out`.
- `realtime.*`
  - Используем для server-backed transport/session failures.
  - Сюда должны ехать: разрыв realtime-сессии, protocol mismatch, bad envelope/payload, refusal/handshake issues, server-backed request failures, которые произошли на websocket/realtime слое.
  - Кандидаты на расширение: request timeout / session disconnected, если текущих cases недостаточно.
- `network.*`
  - Используем для чистых сетевых ошибок нижнего уровня: timeout, unreachable, connection lost, TLS.
  - Если message по сути про HTTP/WebSocket reachability, это не `provider.*`.
- `inference.*`
  - Используем для ошибок model/runtime semantics: cancelled, stream ended early, tool loop/tool execution, rate limit, refusal, unsupported language, guardrail, assets unavailable, decoding failure.
  - Если ошибка относится к исполнению inference, а не к настройке провайдера и не к транспорту, она должна жить здесь.
- `attachment.*`
  - Используем для image/file attachment pipeline.
- `unknown`
  - Только последний fallback, когда мы пока не можем уверенно классифицировать кейс.

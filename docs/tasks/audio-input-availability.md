# Audio input availability (timer only)

## Контекст
- Нужен персистентный баннер при отсутствии микрофона.
- Детект доступности входа — только polling, без подписок на системные события.
- Поведение: soft‑mute входа, без остановки/паузы активной записи.


## Инварианты
- Для детекта доступности входа используем только таймер (polling). Никаких подписок на системные события.
- UI copy для баннера: `Microphone not available. Stop and start recording to retry.`

## Задачи
- [x] Добавить `AudioInputEvent` и `audioInputEvents` в `WhisperTranscriberClient` + Runtime: таймер (общий для iOS/macOS), раз в секунду проверяет доступность input и публикует только при изменении состояния.
- [x] Удалить/отключить все текущие подписки на системные/WhisperKit события, связанные с доступностью input, чтобы осталась только таймерная реализация.
- [x] В `ChatAudioFeature` подписаться на stream, завести `microphoneStatus` (`.ok` / `.disconnected`) и связанный баннер‑текст.
- [x] При `.disconnected` включать `AudioInputSuppression` (soft‑mute), но не стопать/паузить активную запись; при `.ok` выключать suppression и скрывать баннер.
- [x] Действия пользователя (mic toggle / stop) работают без дополнительных требований.

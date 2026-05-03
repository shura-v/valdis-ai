# TTS owner

Статус: завершено.

## Контекст

- В текущем TTS-потоке слишком много слоев пытаются владеть playback-состоянием одновременно:
  - `ChatSpeechFeature`
  - `TtsSession`
  - capability-слои `AppleTtsCapability` / `TtsKitCapability`
- Из-за этого появляются дублирующие state machine, рассинхронизация `stop/started/cancelled`, оптимистичные сбросы состояния и локальные защитные ветки.
- В STT похожая проблема уже была решена через одного хозяина состояния на уровне сессии.

## Цель

- Сделать один источник истины для TTS playback-состояния.
- Перенести владение жизненным циклом playback на уровень `TtsSession`.
- Убрать конкурирующие state machine в верхних и нижних слоях.

## Главные инварианты

- Активное воспроизведение может быть только одно.
- Система не должна проектироваться как поддерживающая несколько одновременных playback.
- Нельзя добавлять `playbackID` и похожие сущности “на всякий случай”, если текущий контракт можно построить без них.
- `ChatSpeechFeature` не должен быть хозяином playback lifecycle; он должен выражать пользовательское намерение и отражать состояние owner-слоя.
- `TextToSpeechRuntime` не должен держать отдельную бизнес-state machine playback; его роль — orchestration boundary к `CapabilitySessions`.
- `TtsKitPlaybackController` не должен быть хозяином пользовательского playback-состояния; его роль — исполняющий слой для конкретного capability.
- Финальные события `started / finished / cancelled / failed` должны определяться одним owner-слоем и уже оттуда подниматься выше.

## Целевой owner

- Owner playback — `TtsSession`.
- Именно `TtsSession` должен владеть единственной внутренней фазой playback, аналогично `SttSession`.
- Минимально допустимые фазы:
  - `idle`
  - `preparing`
  - `speaking`
  - `stopping`
- Если для корректной сериализации переходов нужен внутренний маркер текущего запуска, он должен быть внутренней деталью `TtsSession`, а не общей моделью “нескольких playback”.

## Что должно измениться по слоям

### `ChatSpeechFeature`

- Не хранит самостоятельную truth-модель playback lifecycle.
- Не пытается сам решать, когда playback реально завершился.
- Посылает намерения:
  - start
  - stop
  - pause
  - resume
- Получает owner-driven состояние и отображает его в UI.

### `TtsSession`

- Становится единственным owner playback lifecycle.
- Сериализует переходы:
  - `idle -> preparing -> speaking -> stopping -> idle`
- Гарантирует, что обычный `stop` всегда доводится до одного финального события.
- Гарантирует, что `start` во время активного playback не создает второе параллельное воспроизведение.

### capability-слои

- `AppleTtsCapability` и `TtsKitCapability` не владеют пользовательским playback-state.
- Они не содержат отдельную конкурирующую state machine.
- Они не сериализуют `start/stop` поверх owner-слоя.
- Они держат только технический минимум:
  - кэш SDK;
  - загрузку модели;
  - текущий SDK task;
  - технические механизмы управления выводом и амплитудой.

## Ограничение по идентификаторам

- Не проектировать решение вокруг идеи множества параллельных playback.
- Не вводить новый публичный `playbackID`, если он не обязателен для корректного owner-контракта.
- Если внутренний идентификатор текущего запуска все же нужен для защиты от гонок, он должен быть:
  - внутренним;
  - локальным для owner-слоя;
  - не определяющим архитектуру как многопоточную очередь playback.

## План

### Phase 1 — Зафиксировать owner-контракт

- [x] Описать целевую роль `TtsSession` как единственного owner playback lifecycle.
- [x] Явно определить, какие состояния остаются в `ChatSpeechFeature`, а какие уходят в `TtsSession`.
- [x] Убрать из проектного решения предположение о нескольких параллельных playback.

### Phase 2 — Перенести state machine в `TtsSession`

- [x] Добавить в `TtsSession` единственную внутреннюю фазу playback.
- [x] Перенести туда сериализацию `start/stop/cancel/finish/fail`.
- [x] Сделать так, чтобы `TtsSession` был источником финальных playback-событий.
- [ ] Обработать `CancellationError` как штатную отмену playback, а не как ошибку.

### Phase 3 — Упростить верхние слои

- [x] Упростить `ChatSpeechFeature` до intent + UI projection.
- [x] Упростить `TextToSpeechRuntime`, убрав дублирующий playback lifecycle.
- [x] Проверить, что `stop` и повторный `start` больше не зависят от локальных защитных веток в feature/runtime.

### Phase 4 — Упростить нижний слой

- [x] Убрать отдельный нижний фасад `TtsKitPlaybackController`, перенеся низкоуровневый playback прямо в `TtsKitCapability`.
- [x] Оставить в capability только технический минимум для исполнения одного текущего запуска.
- [x] Убрать из capability-слоев локальную сериализацию `start/stop` поверх owner-слоя.

### Phase 5 — Проверка поведения

- [x] `preparing -> stop`
- [x] `speaking -> stop`
- [x] `speaking(A) -> start(B)`
- [x] быстрый `stop -> start` того же сообщения
- [x] уход с экрана во время `preparing`
- [x] уход с экрана во время `speaking`

### Phase 6 — Добивка модели событий и ошибок

- [x] Зафиксировать `TtsSession` как единственный owner playback lifecycle и главный фасад для клиента/редьюсера.
- [x] Проверить единообразие трактовки `failed / cancelled / playbackEndedEarly / disconnected` в `TtsSession`.
- [x] Добить обработку `CancellationError` по всей TTS-цепочке как штатную отмену playback, а не как ошибку.
- [x] Проверить, что capability-слои не поднимают отмену как `.error(...)` в owner-поток.

### Phase 7 — Добивка нижнего и UI-слоев

- [x] Убрать лишний нижний фасад `TtsKitPlaybackController` и его защитные проверки из штатного playback-потока.
- [x] Проверить, что `ChatSpeechFeature` не держит лишнее подготовленное состояние поверх owner-контракта playback.
- [x] Проверить, не осталось ли в верхних слоях дополнительных локальных трактовок lifecycle-событий помимо owner-state из `TtsSession`.

Примечание:
- `playbackKey`, `errorMessage`, `isPlaybackPaused`, `isPauseSupported` и `currentAmplitude` допустимо оставлять в верхнем слое как UI-derived state.
- Эти поля не считаются owner-state playback lifecycle и не должны использоваться для сериализации `start/stop`, restart-guard'ов или трактовки финальных playback-событий вместо owner-state из `TtsSession`.

## Acceptance

- В системе есть один owner playback lifecycle.
- Обычный `stop` не зависит от конкуренции нескольких state machine.
- Верхние слои не держат дублирующую truth-модель playback.
- Нижний capability-layer не притворяется хозяином состояния.
- Архитектура не предполагает несколько одновременных playback и не усложняется под этот несуществующий сценарий.

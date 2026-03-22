# TTSKit epic

Статус: активная задача.

## Контекст

- В `WhisperKit v0.16.0` появился новый optional product `TTSKit` для on-device text-to-speech на Apple Silicon.
- `TTSKit` умеет явный lifecycle моделей: download, prewarm, load, stream playback, file export.
- В `Valdis` TTS уже идет через capability/session слой:
  - `TtsCapability`
  - `TtsSession`
  - `CapabilitySessionRegistry`
  - `TextToSpeechClient`
- Текущая реализация TTS привязана к Apple system voices и не поддерживает app-managed model provisioning.
- Мы хотим собрать интеграцию `TTSKit` в один эпик, а не размазывать изменения по несвязанным мелким задачам.

## Цель

- Добавить `TTSKit` как новый локальный TTS provider в существующую архитектуру `Valdis`.
- Сохранить единый flow `Setup -> session readiness -> selection -> playback` без прямых special-case вызовов из UI.
- Поддержать явную предзагрузку моделей в стиле текущего STT flow, а не только auto-download при первом воспроизведении.

## Ключевые выводы

- `TTSKit` лучше интегрировать как новый `TtsCapability`, а не как обходной runtime внутри `ChatSpeechFeature`.
- В нашем текущем контракте `TTSVoice.name` по смыслу соответствует `speaker`.
- Для `TTSKit` реальный ключ выбора состоит из `speaker + language`, поэтому уникальность должна жить в `TTSVoice.id`, а не в `name`.
- Минимальный путь для inventory: представлять каждую комбинацию `speaker + language` как отдельный `TTSVoice`.
- Для UX и Setup flow `TTSKit` подключаем через provisioning, а скачивалку в Setup делаем по дизайну и паттерну поведения максимально близко к `Whisper` STT flow.
- Playback и эмиттер амплитуды остаются внутри самой `TTS capability`; UI и `ChatSpeechFeature` продолжают работать только через текущий session/event contract.
- Для `TTSKit` амплитуду пробуем считать по реальному audio chunk stream (`progress.audio`, например через RMS), а не генерировать synthetic random level, как сейчас делает Apple TTS.
- Все ошибки `TTSKit` на границе capability/session слоя приводим к `AppError`; наружу не выносим `NSError`, `TTSError` или raw framework errors.

## Scope

- SPM/Xcode dependency wiring для `TTSKit`.
- Новый TTS provider kind и capability factory wiring.
- Новый локальный `TTS capability` поверх `TTSKit`.
- Setup/inventory/selection flow для голосов и моделей `TTSKit`.
- Model provisioning, download, prewarm, load, remove.
- Адаптация TTS setup UI, где сейчас логика и copy частично Apple-specific.
- Обновление пользовательского copy на сайте `../valdis-site`, где TTS/STT уже описаны как продуктовые возможности.

## Не входит в эпик

- Voice cloning или custom voices сверх того, что already ships в `TTSKit v0.16.0`.
- Большой редизайн `ChatSpeechFeature`.
- Общий рефакторинг capability architecture вне нужного для TTSKit.
- Release copy / changelog до завершения всей задачи.

## План

### Phase 1 — Dependency and provider wiring

- [x] Зафиксировать зависимость `WhisperKit` на релизный тег `v0.17.0` вместо `branch: "main"`.
- [x] Подключить product `TTSKit` в package/project.
- [x] Добавить новый `ProviderKind` для `TTSKit`.
- [x] Обновить bootstrap TTS providers и default selection strategy.

### Phase 2 — Capability surface

- [x] Реализовать новый `TtsCapability` поверх `TTSKit`.
- [x] Подключить его в `TtsCapabilityFactory`.
- [x] Оставить `TextToSpeechClient` и `ChatSpeechFeature` работающими через текущий session contract без UI bypass.
- [x] Привести provider/session errors к `AppError`.

### Phase 3 — Voice and language inventory

- [x] Зафиксировать mapping `speaker -> TTSVoice.name`.
- [x] Зафиксировать encoding `speaker + language -> TTSVoice.id`.
- [x] Подготовить inventory комбинаций `speaker + language` как selection surface.
- [x] Проверить совместимость с текущей language validation в Setup.
- [x] Добавить `TTSKit`-specific language validation в `SetupAggregator`: если язык из `AppSettings` не поддерживается, channel status должен явно сообщать об этом и перечислять поддерживаемые языки через запятую, с грустным смайликом; UI только отображает готовый status.

### Phase 4 — Model provisioning

- [x] Добавить для `TTSKit` явный provisioning flow по аналогии с Whisper STT.
- [x] Поддержать download, progress, cancel, completion, remove.
- [x] Сохранять локальные model artifacts через `installables`.
- [x] Вынести prewarm/load semantics в отдельную общую задачу [audio-prewarm.md](/Users/super/git/valdis-swift/docs/tasks/audio-prewarm.md); не реализовывать это в Setup.

### Phase 5 — Setup UX

- [x] Убрать Apple-only assumptions из TTS setup flow и copy там, где это мешает новому provider.
- [x] Для `TTSKit` download/provisioning UI в Setup сделать по тому же UX-паттерну, что и у `Whisper` STT: состояния, прогресс, cancel/remove и общая композиция экрана.
- [x] Добавить для `TTSKit` отдельный footer в Setup со ссылкой по аналогии с `WhisperKit` в STT Setup.
- [x] Показать состояние модели: not installed / downloading / installed / ready.
- [x] Показать выбор доступных голосов для выбранной модели/provider.
- [x] Не добавлять silent fallback при невалидной конфигурации.

### Phase 6 — Verification

- [x] Тесты на factory/provider wiring.
- [x] Тесты на inventory и selection mapping `speaker + language`.
- [x] Тесты на provisioning lifecycle и installables persistence.
- [x] Тесты на playback/session behavior через существующий TTS contract.

### Phase 7 — Site copy

- [ ] Обновить `../valdis-site/app/privacy/privacyContent.tsx`, где сейчас сказано, что text-to-speech uses Apple system voices.
- [ ] Пересмотреть TTS/STT product copy в `../valdis-site/components/feature276.tsx`.
- [ ] Пересмотреть roadmap/capability copy в `../valdis-site/components/faq16.tsx`.
- [ ] Проверить маркетинговые упоминания voice chat / spoken replies в `../valdis-site/components/pricing7.tsx`, `../valdis-site/components/download2.tsx`, `../valdis-site/components/cta13.tsx`.

## Acceptance

- `TTSKit` подключен как отдельный локальный TTS provider в существующую capability architecture.
- Модели можно скачать заранее, удалить и подготовить до первого воспроизведения.
- Setup и playback используют единый session/inventory flow без special-case bypass из UI.
- `speaker` отображается как `TTSVoice.name`, а уникальный selection key корректно кодирует `speaker + language`.
- Изменение не ломает текущий Apple TTS flow и не требует широкого несвязанного рефакторинга.

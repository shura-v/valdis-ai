# Audio prewarm

Статус: активная задача.

## Контекст

- `STT` и `TTS` оба страдают от first-run latency, но это не setup-проблема.
- `Setup` должен отвечать за download/install/remove ресурсов, а не за runtime warm-up.
- Для `Whisper` STT у нас уже есть provisioning/install flow, но нет отдельного user-facing шага `prewarm/load`.
- Для `TTSKit` хотим поддержать `prewarm/load`, но не тащить это в setup health или в отдельный setup lifecycle state.

## Главная идея

- Триггер для `prewarm` — старт аудио взаимодействия.
- На входе в voice/audio path запускаем `STT` и `TTS` prewarm параллельно.
- `Prewarm` — best-effort runtime optimization, а не часть бизнес-валидации Setup.

## Инварианты

- `Setup` отвечает только за provisioning ресурсов: download, install, remove, validation наличия модели.
- `Prewarm/load` живет в runtime слое, ближе к audio interaction lifecycle.
- `Prewarm` никогда не делает auto-download.
- Если нужная модель не установлена, `prewarm` просто не стартует и не подменяет setup/health ошибки.
- `Prewarm` не должен вводить отдельный user-facing readiness contract поверх существующего `SetupAggregator.ChannelStatus`.
- `Prewarm` должен запускаться один раз на входе в аудио-сценарий, а не на каждый action внутри него.

## Scope

- Общий runtime trigger для `STT` и `TTS` prewarm.
- Параллельный запуск `STT` и `TTS` warm-up при старте audio interaction.
- Явное разделение `provisioning` и `runtime warm-up` в документации и коде.

## Не входит

- Новый setup экран или setup статус для `prewarm`.
- Auto-download отсутствующих моделей.
- Новый отдельный consumer-facing enum статусов поверх `SetupAggregator.ChannelStatus`.

## План

### Phase 1 — Trigger

- [ ] Зафиксировать точку входа в audio interaction, где должен запускаться общий prewarm.
- [ ] Запускать `STT` и `TTS` prewarm параллельно при входе в этот flow.

### Phase 2 — Runtime contract

- [ ] Определить минимальный runtime API для best-effort prewarm без UI bypass.
- [ ] Не смешивать `prewarm/load` с provisioning contract.

### Phase 3 — STT

- [ ] Проверить, какой минимальный warm-up нужен для `Whisper` runtime.
- [ ] Добавить STT prewarm без изменения setup semantics.

### Phase 4 — TTS

- [ ] Определить `TTSKit` prewarm/load path для уменьшения first-run latency.
- [ ] Добавить TTS prewarm без изменения setup semantics.

### Phase 5 — Verification

- [ ] Проверить, что отсутствие модели не превращается в hidden download.
- [ ] Проверить, что audio interaction не блокируется навсегда на warm-up.
- [ ] Проверить, что setup health и runtime warm-up остаются разными слоями.

## Acceptance

- `Prewarm` не живет в `Setup`.
- Точка запуска `prewarm` — вход в аудио-взаимодействие.
- `STT` и `TTS` могут прогреваться параллельно.
- Отсутствие модели продолжает отражаться через существующий setup/health flow, а не маскируется prewarm-логикой.

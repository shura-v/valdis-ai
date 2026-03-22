# Audio prewarm

Статус: выполнено.

## Контекст

- `Audio interaction` страдает от first-run latency, но это не setup-проблема.
- `Setup` должен отвечать за download/install/remove ресурсов, а не за runtime warm-up.
- Для `TTSKit` хотим поддержать `prewarm/load`, но не тащить это в setup health или в отдельный setup lifecycle state.

## Главная идея

- Триггер для `prewarm` — старт аудио взаимодействия.
- На входе в voice/audio path запускаем `TTS` prewarm.
- `Prewarm` — best-effort runtime optimization, а не часть бизнес-валидации Setup.

## Инварианты

- `Setup` отвечает только за provisioning ресурсов: download, install, remove, validation наличия модели.
- `Prewarm/load` живет в runtime слое, ближе к audio interaction lifecycle.
- `Prewarm` никогда не делает auto-download.
- Если нужная модель не установлена, `prewarm` просто не стартует и не подменяет setup/health ошибки.
- `Prewarm` не должен вводить отдельный user-facing readiness contract поверх существующего `SetupAggregator.ChannelStatus`.
- `Prewarm` должен запускаться один раз на входе в аудио-сценарий, а не на каждый action внутри него.

## Scope

- Runtime trigger для `TTS` prewarm при старте audio interaction.
- Явное разделение `provisioning` и `runtime warm-up` в документации и коде.

## Решение по архитектуре

- UI-триггеров два: кнопка микрофона в composer и кнопка в `ChatAvatarControls`.
- Оба UI-триггера должны сходиться в существующий общий audio trigger, а не запускать prewarm отдельно в каждом UI-узле.
- Общая runtime-точка входа для prewarm — вход в audio interaction после схождения этих двух триггеров в единый flow.
- На этой точке входа запускаем только `TTS` prewarm.
- Dispatch идет через текущую `tts` session, а не через Setup и не через прямые вызовы из UI в конкретные provider implementation.
- Session layer не решает provider-specific warm-up логику; она только маршрутизирует вызов в активный provider runtime.
- Каждый `TTS` provider runtime обязан реализовать `prewarm` contract, но может сделать `no-op`, если отдельный warm-up ему не нужен.
- `Apple TTS` рассматриваем как допустимый `no-op` для `prewarm`.
- Для `STT` отдельный runtime `prewarm` на входе в запись не используем: это конфликтует с immediate start audio input и делает warm-up частью критического пути.
- Ошибки `prewarm` наружу выражаются через `AppError` для `TTS`; отдельный app-level error model под провайдера не вводим.
- Provider-specific low-level failure сохраняется как `underlying`/diagnostic context и не считается нашей доменной ошибкой.
- Для `TTS` нужны внятные `AppError` summary/recovery, а `underlying` должен помогать понять конкретную причину сбоя в runtime/provider слое.
- `Prewarm` остается best-effort runtime optimization: не блокирует audio flow, не делает auto-download и не вводит новый readiness/status contract.

## Не входит

- Новый setup экран или setup статус для `prewarm`.
- Auto-download отсутствующих моделей.
- Новый отдельный consumer-facing enum статусов поверх `SetupAggregator.ChannelStatus`.

## План

### Phase 1 — Trigger

- [x] Зафиксировать точку входа в audio interaction, где должен запускаться `TTS` prewarm.
- [x] Запускать `TTS` prewarm при входе в этот flow.

### Phase 2 — Runtime contract

- [x] Определить минимальный runtime API для best-effort prewarm без UI bypass.
- [x] Не смешивать `prewarm/load` с provisioning contract.
- [x] Определить `AppError` contract для `TTS` prewarm с provider-specific `underlying`.

### Phase 3 — STT

- [x] Зафиксировать, что отдельный `STT` prewarm на входе в запись не используем.

### Phase 4 — TTS

- [x] Определить `TTSKit` prewarm/load path для уменьшения first-run latency.
- [x] Добавить TTS prewarm без изменения setup semantics.

### Phase 5 — Verification

- [x] Проверить, что отсутствие модели не превращается в hidden download.
- [x] Проверить, что audio interaction не блокируется навсегда на warm-up.

## Acceptance

- `Prewarm` не живет в `Setup`.
- Точка запуска `prewarm` — вход в аудио-взаимодействие.
- `TTS` может прогреваться на входе в аудио-взаимодействие.
- `STT` не получает отдельный runtime `prewarm` на `recordButtonTapped`.
- Отсутствие модели продолжает отражаться через существующий setup/health flow, а не маскируется prewarm-логикой.
- Ошибки warm-up остаются в `AppError`, а низкоуровневые provider-specific причины видны через `underlying`/diagnostics.

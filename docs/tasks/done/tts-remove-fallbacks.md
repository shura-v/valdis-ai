# TTS: remove silent fallbacks

## Контекст
- В TTS цепочке есть несколько автоматических подстановок (голоса/params), которые маскируют ошибки выбора и приводят к неожиданным сменам голоса.
- Политика обновлена: при существующем выборе никаких фолбэков; при первом входе (выбора нет) допустим авто‑выбор первого голоса как стартовой точки.

## Задачи
- [x] Оставить авто‑выбор **только** когда `selectedVoiceID == nil` (первый вход); запретить подмену, если выбор уже есть: `Valdis/Features/Setup/Steps/TTS/TTSSelectionFeature/TTSSelectionFeature.swift`.
- [x] Авто‑apply допускается только при первичном авто‑выборе; при существующем выборе не перезаписываем selection при невалидном голосе: `Valdis/Features/Setup/Steps/TTS/TTSSelectionFeature/TTSSelectionFeature+Reducer.swift`.
- [x] Убрать подстановку `voiceID` из `modelID` в `Valdis/Core/v2/Capabilities/AppleTtsCapability.swift` (`resolveRequestForSynthesis` не должен чинить параметры).
- [x] Запретить немую подстановку системного голоса в `Valdis/Core/v2/Capabilities/AppleTtsCapability.swift` (`AppleTtsPlaybackRegistry.start` должен фейлить, если `voiceID` не резолвится).
- [x] Убрать фолбэк `params.voiceID ?? selection.resourceID` в `Valdis/Features/Setup/Health/SetupAggregator.swift` (валидность голоса только по `params.voiceID`).
- [x] Убрать фолбэк на `resourceID` в `Valdis/Features/Setup/Capability/CapabilitySetupFeature.swift` при восстановлении выбора TTS (использовать только `params.voiceID`, иначе ошибка выбора).
- [x] Обновить тесты, которые полагаются на фолбэки (TTS selection/health/Apple TTS capability).

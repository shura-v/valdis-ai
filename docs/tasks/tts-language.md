% TTS language handling

- Apple capability сортирует и нормализует список голосов (quality, имя, уникальность) и сразу же отдаёт его в `CapabilityInventoryItem.ttsVoice`; UI/фичи не занимаются сортировкой/очисткой.
- После смены `AppSettings.languageCode` `TTSSelectionFeature` только запрашивает обновлённый список из capability и берёт первый голос — без собственной коэрсии; если голосов нет, capability возвращает `CapabilityError`, который UI показывает напрямую.
- Хранение/обновление `voiceID` происходит через `storageClient.selections.apply`, так что `ChatSpeechFeature` автоматически увидит новый выбор; никаких локальных fallback’ов в runtime не делаем.

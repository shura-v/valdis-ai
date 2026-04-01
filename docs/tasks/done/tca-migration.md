# TCA migration

Статус: выполнена.

## Контекст

- После обновления TCA часть проекта всё ещё использует deprecated API, в первую очередь `withState`.
- Эти места распределены между SwiftUI views, feature/reducer code, clients/dependencies и тестами, поэтому миграцию безопаснее вести небольшими группами.
- Цель этого шага: зафиксировать фронт работ в одном чеклисте и отдельно собрать остальные deprecation warning'и, которые всплывают на текущей сборке.

## Invariants

- Делаем маленькие инкременты без широких рефакторингов "по цепочке".
- Для view-driving state используем актуальный TCA стиль с `@ObservableState` и прямым доступом к store там, где это корректно.
- Не вводим временные адаптеры и не оставляем смешанный стиль доступа без причины.
- После каждого инкремента прогоняем сборку и обновляем задачу по фактическому состоянию warning'ов.

## Plan

### Phase 1 — Main and top-level UI

- [x] Убрать `withState` из [Valdis/Features/Main/MainView.swift](/Users/super/git/valdis-swift/Valdis/Features/Main/MainView.swift).
- [x] Убрать `withState` из [Valdis/Features/About/AboutView.swift](/Users/super/git/valdis-swift/Valdis/Features/About/AboutView.swift).
- [x] Убрать `withState` из [Valdis/Features/Chat/List/ChatListView.swift](/Users/super/git/valdis-swift/Valdis/Features/Chat/List/ChatListView.swift).
- [x] Убрать оставшийся `withState` из [Valdis/Features/Chat/ChatComposerTCARenderer.swift](/Users/super/git/valdis-swift/Valdis/Features/Chat/ChatComposerTCARenderer.swift).

### Phase 2 — Setup UI

- [x] Убрать `withState` из [Valdis/Features/Setup/LLM/Model/ProviderSettingsSetupView.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/LLM/Model/ProviderSettingsSetupView.swift).
- [x] Убрать `withState` из [Valdis/Features/Setup/Capability/CapabilitySetupView.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Capability/CapabilitySetupView.swift).
- [x] Убрать `withState` из [Valdis/Features/Setup/Steps/TTS/Apple/AppleTTSSetupView.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Steps/TTS/Apple/AppleTTSSetupView.swift).
- [x] Убрать `withState` из [Valdis/Features/Setup/Steps/STT/Whisper/WhisperSetupView.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Steps/STT/Whisper/WhisperSetupView.swift).
- [x] Убрать `withState` из [Valdis/Features/Setup/Steps/Tools/ToolsSetupView.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Steps/Tools/ToolsSetupView.swift).

### Phase 3 — Feature and reducer logic

- [x] Убрать `withState` из [Valdis/Features/Setup/Capability/CapabilitySetupFeature.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Capability/CapabilitySetupFeature.swift).
- [x] Убрать `withState` из [Valdis/Features/Chat/Speech/ChatSpeechFeature.swift](/Users/super/git/valdis-swift/Valdis/Features/Chat/Speech/ChatSpeechFeature.swift).
- [x] Убрать `withState` из [Valdis/Features/Chat/Audio/ChatAudioFeature+Methods.swift](/Users/super/git/valdis-swift/Valdis/Features/Chat/Audio/ChatAudioFeature+Methods.swift).
- [x] Убрать `withState` из [Valdis/Features/ChatConversation/ChatConversationFeature/ChatConversationFeature+VoiceGender.swift](/Users/super/git/valdis-swift/Valdis/Features/ChatConversation/ChatConversationFeature/ChatConversationFeature+VoiceGender.swift).
- [x] Убрать `withState` из [Valdis/Features/Setup/Health/SetupAggregator.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Health/SetupAggregator.swift).

### Phase 4 — Clients and infrastructure

- [x] Убрать `withState` из [Valdis/Core/Dependencies/SetupClients/SetupAggregatorClient.swift](/Users/super/git/valdis-swift/Valdis/Core/Dependencies/SetupClients/SetupAggregatorClient.swift).
- [x] Убрать `withState` из [Valdis/Core/Dependencies/ChatClients/ChatSettingsClient.swift](/Users/super/git/valdis-swift/Valdis/Core/Dependencies/ChatClients/ChatSettingsClient.swift).
- [x] Убрать `withState` из [Valdis/Core/Infrastructure/Networking/Realtime/RealtimeEventEmitter.swift](/Users/super/git/valdis-swift/Valdis/Core/Infrastructure/Networking/Realtime/RealtimeEventEmitter.swift).
- [x] Убрать `withState` из [Valdis/Core/v2/History/HistoryPipeline.swift](/Users/super/git/valdis-swift/Valdis/Core/v2/History/HistoryPipeline.swift).

### Phase 5 — Tests and cleanup

- [x] Убрать `withState` из [ValdisTests/AppSettingsFeatureTests.swift](/Users/super/git/valdis-swift/ValdisTests/AppSettingsFeatureTests.swift).
- [x] Убрать `withState` из [Valdis/Features/About/AboutView.swift](/Users/super/git/valdis-swift/Valdis/Features/About/AboutView.swift).
- [x] Убрать `withState` из [Valdis/Features/Chat/List/ChatListView.swift](/Users/super/git/valdis-swift/Valdis/Features/Chat/List/ChatListView.swift).
- [x] Убрать оставшийся `withState` из [Valdis/Features/Chat/ChatComposerTCARenderer.swift](/Users/super/git/valdis-swift/Valdis/Features/Chat/ChatComposerTCARenderer.swift).
- [x] Убрать `withState` из [Valdis/Features/Setup/LLM/Model/ProviderSettingsSetupView.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/LLM/Model/ProviderSettingsSetupView.swift).
- [x] Убрать `withState` из [Valdis/Features/Setup/Capability/CapabilitySetupView.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Capability/CapabilitySetupView.swift).
- [x] Убрать `withState` из [Valdis/Features/Setup/Steps/TTS/Apple/AppleTTSSetupView.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Steps/TTS/Apple/AppleTTSSetupView.swift).
- [x] Убрать `withState` из [Valdis/Features/Setup/Steps/STT/Whisper/WhisperSetupView.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Steps/STT/Whisper/WhisperSetupView.swift).
- [x] Убрать `withState` из [Valdis/Features/Setup/Steps/Tools/ToolsSetupView.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Steps/Tools/ToolsSetupView.swift).
- [x] Убрать `withState` из [Valdis/Features/Setup/Capability/CapabilitySetupFeature.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Capability/CapabilitySetupFeature.swift).
- [x] Убрать `withState` из [Valdis/Features/Chat/Speech/ChatSpeechFeature.swift](/Users/super/git/valdis-swift/Valdis/Features/Chat/Speech/ChatSpeechFeature.swift).
- [x] Убрать `withState` из [Valdis/Features/Chat/Audio/ChatAudioFeature+Methods.swift](/Users/super/git/valdis-swift/Valdis/Features/Chat/Audio/ChatAudioFeature+Methods.swift).
- [x] Убрать `withState` из [Valdis/Features/ChatConversation/ChatConversationFeature/ChatConversationFeature+VoiceGender.swift](/Users/super/git/valdis-swift/Valdis/Features/ChatConversation/ChatConversationFeature/ChatConversationFeature+VoiceGender.swift).
- [x] Убрать `withState` из [Valdis/Features/Setup/Health/SetupAggregator.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Health/SetupAggregator.swift).
- [x] Убрать `withState` из [Valdis/Core/Dependencies/SetupClients/SetupAggregatorClient.swift](/Users/super/git/valdis-swift/Valdis/Core/Dependencies/SetupClients/SetupAggregatorClient.swift).
- [x] Убрать `withState` из [Valdis/Core/Dependencies/ChatClients/ChatSettingsClient.swift](/Users/super/git/valdis-swift/Valdis/Core/Dependencies/ChatClients/ChatSettingsClient.swift).
- [x] Убрать `withState` из [Valdis/Core/Infrastructure/Networking/Realtime/RealtimeEventEmitter.swift](/Users/super/git/valdis-swift/Valdis/Core/Infrastructure/Networking/Realtime/RealtimeEventEmitter.swift).
- [x] Убрать `withState` из [Valdis/Core/v2/History/HistoryPipeline.swift](/Users/super/git/valdis-swift/Valdis/Core/v2/History/HistoryPipeline.swift).
- [x] Убрать `withState` из [ValdisTests/AppSettingsFeatureTests.swift](/Users/super/git/valdis-swift/ValdisTests/AppSettingsFeatureTests.swift).
- [x] После каждой группы заново прогонять поиск по `withState` и обновлять чекбоксы по факту.
- [x] После завершения миграции убедиться, что `rg -n "\\bwithState\\b"` по проекту пустой.

## Current inventory

### withState usage by file

- [x] [Valdis/Features/Main/MainView.swift](/Users/super/git/valdis-swift/Valdis/Features/Main/MainView.swift) — 7
- [x] [Valdis/Features/Setup/LLM/Model/ProviderSettingsSetupView.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/LLM/Model/ProviderSettingsSetupView.swift) — 5
- [x] [Valdis/Features/Setup/Capability/CapabilitySetupView.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Capability/CapabilitySetupView.swift) — 4
- [x] [Valdis/Core/Dependencies/SetupClients/SetupAggregatorClient.swift](/Users/super/git/valdis-swift/Valdis/Core/Dependencies/SetupClients/SetupAggregatorClient.swift) — 4
- [x] [Valdis/Features/Setup/Steps/TTS/Apple/AppleTTSSetupView.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Steps/TTS/Apple/AppleTTSSetupView.swift) — 3
- [x] [Valdis/Features/Setup/Steps/STT/Whisper/WhisperSetupView.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Steps/STT/Whisper/WhisperSetupView.swift) — 3
- [x] [Valdis/Features/Setup/Steps/Tools/ToolsSetupView.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Steps/Tools/ToolsSetupView.swift) — 2
- [x] [Valdis/Features/Chat/Speech/ChatSpeechFeature.swift](/Users/super/git/valdis-swift/Valdis/Features/Chat/Speech/ChatSpeechFeature.swift) — 2
- [x] [Valdis/Features/Chat/List/ChatListView.swift](/Users/super/git/valdis-swift/Valdis/Features/Chat/List/ChatListView.swift) — 2
- [x] [Valdis/Core/Dependencies/ChatClients/ChatSettingsClient.swift](/Users/super/git/valdis-swift/Valdis/Core/Dependencies/ChatClients/ChatSettingsClient.swift) — 2
- [x] [ValdisTests/AppSettingsFeatureTests.swift](/Users/super/git/valdis-swift/ValdisTests/AppSettingsFeatureTests.swift) — 1
- [x] [Valdis/Features/Setup/Health/SetupAggregator.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Health/SetupAggregator.swift) — 1
- [x] [Valdis/Features/Setup/Capability/CapabilitySetupFeature.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Capability/CapabilitySetupFeature.swift) — 1
- [x] [Valdis/Features/ChatConversation/ChatConversationFeature/ChatConversationFeature+VoiceGender.swift](/Users/super/git/valdis-swift/Valdis/Features/ChatConversation/ChatConversationFeature/ChatConversationFeature+VoiceGender.swift) — 1
- [x] [Valdis/Features/Chat/ChatComposerTCARenderer.swift](/Users/super/git/valdis-swift/Valdis/Features/Chat/ChatComposerTCARenderer.swift) — 1
- [x] [Valdis/Features/Chat/Audio/ChatAudioFeature+Methods.swift](/Users/super/git/valdis-swift/Valdis/Features/Chat/Audio/ChatAudioFeature+Methods.swift) — 1
- [x] [Valdis/Features/About/AboutView.swift](/Users/super/git/valdis-swift/Valdis/Features/About/AboutView.swift) — 1
- [x] [Valdis/Core/v2/History/HistoryPipeline.swift](/Users/super/git/valdis-swift/Valdis/Core/v2/History/HistoryPipeline.swift) — 1
- [x] [Valdis/Core/Infrastructure/Networking/Realtime/RealtimeEventEmitter.swift](/Users/super/git/valdis-swift/Valdis/Core/Infrastructure/Networking/Realtime/RealtimeEventEmitter.swift) — 1

## Other deprecations from build

- [x] Снять свежий список deprecation warning'ов со сборки в чистом `DerivedData`.
- [x] Разнести найденные deprecations по группам: TCA, SwiftUI/AppKit, platform APIs, package APIs.
- [x] Добавить в эту задачу точный список файлов и warning messages помимо `withState`.

### TCA

- [x] Заменить deprecated `reduce(into:action:)` на `body` + `Reduce` в [Valdis/Features/Setup/Capability/Providers/OllamaSetupFeature.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Capability/Providers/OllamaSetupFeature.swift#L62).
- [x] Заменить deprecated `reduce(into:action:)` на `body` + `Reduce` в [Valdis/Features/Setup/Capability/Providers/OpenAICompatibleSetupFeature.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Capability/Providers/OpenAICompatibleSetupFeature.swift#L73).
- [x] Заменить deprecated `reduce(into:action:)` на `body` + `Reduce` в [Valdis/Features/Setup/Capability/Providers/AnthropicSetupFeature.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Capability/Providers/AnthropicSetupFeature.swift#L72).
- [x] Заменить deprecated `reduce(into:action:)` на `body` + `Reduce` в [Valdis/Features/Setup/Capability/Providers/ServerBackedSetupFeature.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Capability/Providers/ServerBackedSetupFeature.swift#L145).
- [x] Заменить deprecated `reduce(into:action:)` на `body` + `Reduce` в [Valdis/Features/Setup/Capability/Providers/AppleProviderSetupFeature.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Capability/Providers/AppleProviderSetupFeature.swift#L23).
- [x] Заменить deprecated `reduce(into:action:)` на `body` + `Reduce` в [Valdis/Features/Setup/Capability/Providers/WhisperProviderSetupFeature.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Capability/Providers/WhisperProviderSetupFeature.swift#L23).
- [x] Заменить deprecated `reduce(into:action:)` на `body` + `Reduce` в [Valdis/Features/Setup/Capability/Providers/TtsKitProviderSetupFeature.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Capability/Providers/TtsKitProviderSetupFeature.swift#L23).
- [x] Заменить deprecated `reduce(into:action:)` на `body` + `Reduce` в [Valdis/Features/Setup/Health/SetupHealthCheckFeature.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Health/SetupHealthCheckFeature.swift#L117).
- [x] Заменить deprecated `reduce(into:action:)` на `body` + `Reduce` в [Valdis/Features/Setup/LLM/Model/LLMSelectionFeature.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/LLM/Model/LLMSelectionFeature.swift#L183).
- [x] Заменить deprecated `reduce(into:action:)` на `body` + `Reduce` в [Valdis/Features/Setup/Steps/STT/Whisper/WhisperSelectionFeature/WhisperSelectionFeature.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Steps/STT/Whisper/WhisperSelectionFeature/WhisperSelectionFeature.swift#L96).
- [x] Проверить, почему предупреждение не всплыло на текущем build-pass, но код ещё использует `reduce(into:action:)` в [Valdis/Features/Setup/Steps/TTS/TTSSelectionFeature/TTSSelectionFeature+Reducer.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Steps/TTS/TTSSelectionFeature/TTSSelectionFeature+Reducer.swift#L7).
  Итог: это helper-реализация, вызываемая из основного `body`, а не самостоятельный deprecated reducer entrypoint.
- [x] Проверить, почему предупреждение не всплыло на текущем build-pass, но код ещё использует `reduce(into:action:)` в [Valdis/Features/ChatConversation/ChatConversationFeature/ChatConversationFeature+Reducer.swift](/Users/super/git/valdis-swift/Valdis/Features/ChatConversation/ChatConversationFeature/ChatConversationFeature+Reducer.swift#L6).
  Итог: это helper-реализация, вызываемая из основного `body`, а не самостоятельный deprecated reducer entrypoint.
- [x] Проверить, почему предупреждение не всплыло на текущем build-pass, но код ещё использует `reduce(into:action:)` в [Valdis/Features/Chat/Audio/ChatAudioFeature+Reducer.swift](/Users/super/git/valdis-swift/Valdis/Features/Chat/Audio/ChatAudioFeature+Reducer.swift#L4).
  Итог: предупреждение не появлялось из-за helper-структуры, но отсутствие `body` в [Valdis/Features/Chat/Audio/ChatAudioFeature.swift](/Users/super/git/valdis-swift/Valdis/Features/Chat/Audio/ChatAudioFeature.swift) было отдельным функциональным багом и исправлено.
- [x] Заменить deprecated child reducer initialization в [Valdis/Features/Setup/Capability/CapabilitySetupFeature.swift](/Users/super/git/valdis-swift/Valdis/Features/Setup/Capability/CapabilitySetupFeature.swift#L454).
  Предупреждение: `init(state:action:child:fileID:filePath:line:column:)` deprecated, использовать `@Reducer enum` или `ifCaseLet(_:action:)`.

### Package API

- [x] Проверить deprecated `maxTokens` assignment для non-OpenAI path в [Valdis/Core/v2/Capabilities/OpenAICompatibleLlmCapability+OpenAI.swift](/Users/super/git/valdis-swift/Valdis/Core/v2/Capabilities/OpenAICompatibleLlmCapability+OpenAI.swift#L39).
  Итог: fallback сохранён для non-OpenAI chat completions ради совместимости провайдеров; `maxCompletionTokens` остаётся основным полем для OpenAI.

### Platform API

- [x] Заменить deprecated `Bundle.main.appStoreReceiptURL` в [Valdis/Features/About/AboutInfo.swift](/Users/super/git/valdis-swift/Valdis/Features/About/AboutInfo.swift#L128).
  Предупреждение: deprecated on macOS 15, использовать `AppTransaction.shared` и `Transaction.all` из `StoreKit`.

### Newly surfaced after reducer migration

- [x] Убрать deprecated `ViewStoreOf`, `ViewStore` и `ViewStore.init(_:observe:)` из [Valdis/Features/Main/MainView.swift](/Users/super/git/valdis-swift/Valdis/Features/Main/MainView.swift#L21).

## Acceptance

- Есть единый task-файл с разбивкой миграции по группам.
- Есть зафиксированный список всех текущих `withState` usage.
- Есть отдельный список остальных deprecations, подтверждённых реальной сборкой.
- Миграцию можно выполнять поэтапно, отмечая чекбоксы сразу после завершения каждого шага.

---
name: valdis-tca
description: "Применяй при разработке и ревью TCA-фич Valdis: reducers, Store и SwiftUI, дочерние фичи и навигация, зависимости, эффекты и тесты с TestStore."
---

# TCA в Valdis

Сверяй API с версией `swift-composable-architecture` в [Package.resolved](../../../Valdis.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved). Для документации и примеров upstream выбирай этот тег, а не `main`.

- **Reducer.** Используй `@Reducer` и `@ObservableState` для состояния, которое читает UI. Композиция и scoping — через `\.child` и `store.scope(state: \.child, action: \.child)`. Для enum вне синтеза макроса добавляй `@CasePathable` и `@dynamicMemberLookup` там, где нужны case key paths; не используй `/Enum.case`.
- **SwiftUI.** Храни `StoreOf<Feature>` во view. Опционального ребёнка раскрывай через `if let`, коллекцию через `ForEach`, enum через `switch`, презентацию через `@Presents` и нативные sheet/alert. Пример: [CapabilitySetupView](../../../Valdis/Features/Setup/Capability/CapabilitySetupView.swift). Не добавляй `WithViewStore`, `SwitchStore`, `CaseLet`, `IfLetStore`, `ForEachStore` или Perception.
- **Действия и зависимости.** UI отправляет действия на main actor; соблюдай изоляцию `Store` при передаче через async-границу. Настройки меняй через action и `DefaultsClient`, без записи в `UserDefaults` из view. В chat-редьюсерах используй подходящий клиент: `ChatClockClient`, `ConversationsClient`, `ConversationCommandsClient`, `MessagesClient`, `ChatSettingsClient` или `ChatSelectionClient`. Доступ к хранилищу, транспорту и capability-сессиям остаётся в live-реализации клиента.
- **Эффекты.** Долгоживущий эффект привязывай к жизненному циклу фичи. В [SetupHealthCheckFeature](../../../Valdis/Features/Setup/Health/SetupHealthCheckFeature.swift) подписка посылает action на каждый снимок, а повторный старт отменяет прежнюю подписку.
- **Тесты.** Один сценарий — один наблюдаемый результат. Подменяй только нужные зависимости; выбирай исчерпывающие ожидания, когда порядок всех переходов — часть контракта. В [парном TestStore-тесте](../../../ValdisTests/Setup/SetupHealthCheckFeatureTests.swift) `TestClock` управляет `continuousClock` редьюсера: `send` → `clock.advance` → `receive`, без реального ожидания. Правила для `.noop`, `.spy`, стримов и отмены — в [docs/tests.md](../../../docs/tests.md).

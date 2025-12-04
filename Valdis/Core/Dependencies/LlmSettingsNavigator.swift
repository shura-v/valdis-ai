import Dependencies
import Foundation

struct LlmSettingsNavigator: Sendable {
    var open: @Sendable () async -> Void
}

extension LlmSettingsNavigator {
    static let noop = Self(open: {})
}

private enum LlmSettingsNavigatorKey: DependencyKey {
    static let liveValue: LlmSettingsNavigator = .noop
    static let testValue: LlmSettingsNavigator = .noop
    static let previewValue: LlmSettingsNavigator = .noop
}

extension DependencyValues {
    var llmSettingsNavigator: LlmSettingsNavigator {
        get { self[LlmSettingsNavigatorKey.self] }
        set { self[LlmSettingsNavigatorKey.self] = newValue }
    }
}

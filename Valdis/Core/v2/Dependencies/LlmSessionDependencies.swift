import Dependencies
import Foundation

private enum SessionRegistryKey: DependencyKey {
    static let liveValue = SessionRegistry()
    static let testValue = SessionRegistry()
    static let previewValue = SessionRegistry()
}

private enum LlmCapabilityFactoryKey: DependencyKey {
    static let liveValue: LlmCapabilityFactory = .legacyBridged()
    static let testValue: LlmCapabilityFactory = .unsupported
    static let previewValue: LlmCapabilityFactory = .unsupported
}

private enum SttCapabilityFactoryKey: DependencyKey {
    static let liveValue: SttCapabilityFactory = .unsupported
    static let testValue: SttCapabilityFactory = .unsupported
    static let previewValue: SttCapabilityFactory = .unsupported
}

private enum TtsCapabilityFactoryKey: DependencyKey {
    static let liveValue: TtsCapabilityFactory = .unsupported
    static let testValue: TtsCapabilityFactory = .unsupported
    static let previewValue: TtsCapabilityFactory = .unsupported
}

private enum SessionPolicyKey: DependencyKey {
    static let liveValue = SessionPolicy()
    static let testValue = SessionPolicy()
    static let previewValue = SessionPolicy()
}

extension DependencyValues {
    var sessionRegistry: SessionRegistry {
        get { self[SessionRegistryKey.self] }
        set { self[SessionRegistryKey.self] = newValue }
    }

    var llmCapabilityFactory: LlmCapabilityFactory {
        get { self[LlmCapabilityFactoryKey.self] }
        set { self[LlmCapabilityFactoryKey.self] = newValue }
    }

    var sttCapabilityFactory: SttCapabilityFactory {
        get { self[SttCapabilityFactoryKey.self] }
        set { self[SttCapabilityFactoryKey.self] = newValue }
    }

    var ttsCapabilityFactory: TtsCapabilityFactory {
        get { self[TtsCapabilityFactoryKey.self] }
        set { self[TtsCapabilityFactoryKey.self] = newValue }
    }

    var sessionPolicy: SessionPolicy {
        get { self[SessionPolicyKey.self] }
        set { self[SessionPolicyKey.self] = newValue }
    }
}

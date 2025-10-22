import Dependencies
import Foundation

struct V2LlmSessionClient: Sendable {
    var events: @Sendable (_ descriptor: ProviderDescriptor) -> AsyncStream<ServerBackedSessionEvent>

    init(events: @escaping @Sendable (_ descriptor: ProviderDescriptor) -> AsyncStream<ServerBackedSessionEvent>) {
        self.events = events
    }
}

extension V2LlmSessionClient {
    static let noop = Self { _ in
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}

private enum V2LlmSessionClientKey: DependencyKey {
    static let liveValue: V2LlmSessionClient = .noop
    static let testValue: V2LlmSessionClient = .noop
    static let previewValue: V2LlmSessionClient = .noop
}

extension DependencyValues {
    var v2LlmSession: V2LlmSessionClient {
        get { self[V2LlmSessionClientKey.self] }
        set { self[V2LlmSessionClientKey.self] = newValue }
    }
}

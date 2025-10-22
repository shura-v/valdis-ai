import Dependencies
import Foundation

public struct V2LlmSessionClient: Sendable {
    public var events: @Sendable (_ descriptor: ProviderDescriptor) -> AsyncStream<ServerBackedSessionEvent>

    public init(events: @escaping @Sendable (_ descriptor: ProviderDescriptor) -> AsyncStream<ServerBackedSessionEvent>) {
        self.events = events
    }
}

extension V2LlmSessionClient {
    public static let noop = Self { _ in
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

public extension DependencyValues {
    var v2LlmSession: V2LlmSessionClient {
        get { self[V2LlmSessionClientKey.self] }
        set { self[V2LlmSessionClientKey.self] = newValue }
    }
}

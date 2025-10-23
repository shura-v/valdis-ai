import Dependencies
import Foundation

struct V2LlmSessionClient: Sendable {
    var events: @Sendable (_ descriptor: ProviderDescriptor) -> AsyncStream<LlmSessionEvent>

    init(events: @escaping @Sendable (_ descriptor: ProviderDescriptor) -> AsyncStream<LlmSessionEvent>) {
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
    static let liveValue: V2LlmSessionClient = .live
    static let testValue: V2LlmSessionClient = .noop
    static let previewValue: V2LlmSessionClient = .noop
}

extension DependencyValues {
    var v2LlmSession: V2LlmSessionClient {
        get { self[V2LlmSessionClientKey.self] }
        set { self[V2LlmSessionClientKey.self] = newValue }
    }
}

private extension V2LlmSessionClient {
    static var live: V2LlmSessionClient {
        V2LlmSessionClient { descriptor in
            let context = V2LlmSessionClientLiveContext()
            return context.stream(for: descriptor)
        }
    }
}

private struct V2LlmSessionClientLiveContext {
    @Dependency(\.sessionRegistry) private var registry
    @Dependency(\.llmCapabilityFactory) private var capabilityFactory
    @Dependency(\.sessionPolicy) private var sessionPolicy

    func stream(for descriptor: ProviderDescriptor) -> AsyncStream<LlmSessionEvent> {
        AsyncStream { continuation in
            let task = Task<Void, Never> {
                let key = SessionKey(
                    capability: .llm,
                    providerID: descriptor.id,
                    descriptor: descriptor
                )

                do {
                    try await registry.withSession(
                        key: key,
                        create: {
                            let capability = try await capabilityFactory.make(descriptor)
                            return LlmSession(
                                descriptor: descriptor,
                                capability: capability,
                                policy: sessionPolicy
                            )
                        },
                        onTeardown: { session in
                            await session.teardown()
                        }
                    ) { session in
                        let events = await session.events()
                        for await event in events {
                            continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    // Consumer cancelled; the stream already terminated.
                } catch {
                    let payload = ServerBackedErrorEvent(message: error.localizedDescription)
                    continuation.yield(.error(payload))
                    continuation.finish()
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

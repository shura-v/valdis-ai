import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct RealtimeServerConnectionClient: Sendable {
    var installRetryAction: @Sendable (_ handler: @escaping @Sendable () async -> Void) async -> Void
    var clearRetryAction: @Sendable () async -> Void
    var setIdle: @Sendable () async -> Void
    var setConnecting: @Sendable (_ attemptedPort: Int?) async -> Void
    var setDisconnecting: @Sendable (_ currentPort: Int?) async -> Void
    var setConnected: @Sendable (_ port: Int?) async -> Void
    var setError: @Sendable (_ error: NSError, _ attemptedPort: Int?) async -> Void
}

extension RealtimeServerConnectionClient {
    static let unimplemented = Self(
        installRetryAction: { _ in XCTFail("RealtimeServerConnectionClient.installRetryAction is unimplemented") },
        clearRetryAction: { XCTFail("RealtimeServerConnectionClient.clearRetryAction is unimplemented") },
        setIdle: { XCTFail("RealtimeServerConnectionClient.setIdle is unimplemented") },
        setConnecting: { _ in XCTFail("RealtimeServerConnectionClient.setConnecting is unimplemented") },
        setDisconnecting: { _ in XCTFail("RealtimeServerConnectionClient.setDisconnecting is unimplemented") },
        setConnected: { _ in XCTFail("RealtimeServerConnectionClient.setConnected is unimplemented") },
        setError: { _, _ in XCTFail("RealtimeServerConnectionClient.setError is unimplemented") }
    )

    static func live(context: RealtimeServerConnectionContext) -> Self {
        Self(
            installRetryAction: { handler in
                await MainActor.run {
                    context.retryAction = {
                        Task<Void, Never> {
                            await handler()
                        }
                    }
                }
            },
            clearRetryAction: {
                await MainActor.run {
                    context.clearRetryAction()
                }
            },
            setIdle: {
                await MainActor.run {
                    context.setIdle()
                }
            },
            setConnecting: { attemptedPort in
                await MainActor.run {
                    context.setConnecting(attemptedPort: attemptedPort)
                }
            },
            setDisconnecting: { currentPort in
                await MainActor.run {
                    context.setDisconnecting(currentPort: currentPort)
                }
            },
            setConnected: { port in
                await MainActor.run {
                    context.setConnected(port: port)
                }
            },
            setError: { error, attemptedPort in
                await MainActor.run {
                    context.setError(error, attemptedPort: attemptedPort)
                }
            }
        )
    }
}

private enum RealtimeServerConnectionClientKey: DependencyKey {
    static let liveValue = RealtimeServerConnectionClient.unimplemented
}

extension RealtimeServerConnectionClientKey: TestDependencyKey {
    static let previewValue = RealtimeServerConnectionClient.unimplemented
    static let testValue = RealtimeServerConnectionClient.unimplemented
}

extension DependencyValues {
    var realtimeServerConnection: RealtimeServerConnectionClient {
        get { self[RealtimeServerConnectionClientKey.self] }
        set { self[RealtimeServerConnectionClientKey.self] = newValue }
    }
}

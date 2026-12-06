import ComposableArchitecture
import Foundation
import IssueReporting

struct ClientToolCatalogInvalidationClient: Sendable {
    var invalidate: @Sendable () async -> Void
    var observe: @Sendable () -> AsyncStream<Void>
}

extension ClientToolCatalogInvalidationClient {
    static let unimplemented = Self(
        invalidate: {
            reportIssue("ClientToolCatalogInvalidationClient.invalidate is unimplemented")
        },
        observe: {
            reportIssue("ClientToolCatalogInvalidationClient.observe is unimplemented")
            return AsyncStream { continuation in
                continuation.finish()
            }
        }
    )

    static let live = Self(
        invalidate: {
            NotificationCenter.default.post(name: .clientToolCatalogInvalidated, object: nil)
        },
        observe: {
            AsyncStream { continuation in
                let token = NotificationCenter.default.addObserver(
                    forName: .clientToolCatalogInvalidated,
                    object: nil,
                    queue: .main
                ) { _ in
                    continuation.yield(())
                }
                let observer = _ClientToolCatalogInvalidationObserver(token: token)
                continuation.onTermination = { _ in
                    NotificationCenter.default.removeObserver(observer.token)
                }
            }
        }
    )

    static let testValue = Self(
        invalidate: {},
        observe: {
            AsyncStream { continuation in
                continuation.finish()
            }
        }
    )
}

private struct _ClientToolCatalogInvalidationObserver: @unchecked Sendable {
    let token: NSObjectProtocol
}

private extension Notification.Name {
    static let clientToolCatalogInvalidated = Notification.Name("clientToolCatalogInvalidated")
}

private enum ClientToolCatalogInvalidationClientKey: DependencyKey, TestDependencyKey {
    static let liveValue = ClientToolCatalogInvalidationClient.live
    static let testValue = ClientToolCatalogInvalidationClient.testValue
    static let previewValue = ClientToolCatalogInvalidationClient.testValue
}

extension DependencyValues {
    var clientToolCatalogInvalidation: ClientToolCatalogInvalidationClient {
        get { self[ClientToolCatalogInvalidationClientKey.self] }
        set { self[ClientToolCatalogInvalidationClientKey.self] = newValue }
    }
}

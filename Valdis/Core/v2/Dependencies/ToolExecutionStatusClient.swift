import Dependencies
import Foundation
import IssueReporting

struct ToolExecutionStatusClient: Sendable {
    var observe: @Sendable (_ conversationID: UUID) async -> AsyncStream<[ToolExecutionStatus]>
    var current: @Sendable (_ conversationID: UUID) async -> [ToolExecutionStatus]

    init(
        observe: @escaping @Sendable (_ conversationID: UUID) async -> AsyncStream<[ToolExecutionStatus]> = { _ in
            AsyncStream { $0.finish() }
        },
        current: @escaping @Sendable (_ conversationID: UUID) async -> [ToolExecutionStatus] = { _ in [] }
    ) {
        self.observe = observe
        self.current = current
    }
}

extension ToolExecutionStatusClient {
    static let noop = Self()

    static let unimplemented = Self(
        observe: { _ in
            reportIssue("ToolExecutionStatusClient.observe is unimplemented")
            return AsyncStream { $0.finish() }
        },
        current: { _ in
            reportIssue("ToolExecutionStatusClient.current is unimplemented")
            return []
        }
    )

    static func live(tracker: ToolExecutionStatusTracker) -> Self {
        Self(
            observe: { conversationID in
                await tracker.observe(conversationID: conversationID)
            },
            current: { conversationID in
                await tracker.snapshot(conversationID: conversationID)
            }
        )
    }
}

private enum ToolExecutionStatusClientKey: DependencyKey {
    static let liveValue = ToolExecutionStatusClient.unimplemented
    static let testValue = ToolExecutionStatusClient.noop
    static let previewValue = ToolExecutionStatusClient.noop
}

extension DependencyValues {
    var toolExecutionStatus: ToolExecutionStatusClient {
        get { self[ToolExecutionStatusClientKey.self] }
        set { self[ToolExecutionStatusClientKey.self] = newValue }
    }
}

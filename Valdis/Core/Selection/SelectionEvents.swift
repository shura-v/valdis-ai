import Dependencies
import XCTestDynamicOverlay

struct SelectionEvents: Sendable {
    var stream: @Sendable () async -> AsyncStream<SelectionClientEvent>
}

extension SelectionEvents {
    static let unimplemented = Self(
        stream: {
            XCTFail("SelectionEvents.stream is unimplemented")
            return AsyncStream { continuation in
                continuation.finish()
            }
        }
    )
}

private enum SelectionEventsKey: DependencyKey, TestDependencyKey {
    static let liveValue: SelectionEvents = .unimplemented
    static let testValue: SelectionEvents = .unimplemented
}

extension DependencyValues {
    var selectionEvents: SelectionEvents {
        get { self[SelectionEventsKey.self] }
        set { self[SelectionEventsKey.self] = newValue }
    }
}

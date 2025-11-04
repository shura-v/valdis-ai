import Foundation

struct HistorySession: Sendable {
    enum Mode: Sendable {
        case sharedWithLlm
        case dedicated
        case noop
    }

    var mode: Mode
    private let teardownClosure: @Sendable () async -> Void

    init(
        mode: Mode = .dedicated,
        teardown: @escaping @Sendable () async -> Void = {}
    ) {
        self.mode = mode
        self.teardownClosure = teardown
    }

    func withMode(_ mode: Mode) -> HistorySession {
        HistorySession(
            mode: mode,
            teardown: teardownClosure
        )
    }

    func teardown() async {
        await teardownClosure()
    }
}

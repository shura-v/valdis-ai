import Foundation

struct HistorySession: Sendable {
    enum Mode: Sendable {
        case sharedWithLlm
        case dedicated
        case noop
    }

    var descriptor: ProviderDescriptor
    var mode: Mode
    private let teardownClosure: @Sendable () async -> Void

    init(
        descriptor: ProviderDescriptor,
        mode: Mode = .dedicated,
        teardown: @escaping @Sendable () async -> Void = {}
    ) {
        self.descriptor = descriptor
        self.mode = mode
        self.teardownClosure = teardown
    }

    func withMode(_ mode: Mode) -> HistorySession {
        HistorySession(
            descriptor: descriptor,
            mode: mode,
            teardown: teardownClosure
        )
    }

    func teardown() async {
        await teardownClosure()
    }
}

import Foundation

struct HistorySession: Sendable {
    enum Mode: Sendable {
        case sharedWithLlm
        case dedicated
        case noop
    }

    var mode: Mode
    var transport: (any TransportConnection)?
    private let teardownClosure: @Sendable () async -> Void

    init(
        mode: Mode = .dedicated,
        transport: (any TransportConnection)? = nil,
        teardown: @escaping @Sendable () async -> Void = {}
    ) {
        self.mode = mode
        self.transport = transport
        self.teardownClosure = teardown
    }

    func withMode(_ mode: Mode) -> HistorySession {
        HistorySession(
            mode: mode,
            transport: transport,
            teardown: teardownClosure
        )
    }

    func withTransport(_ transport: (any TransportConnection)?) -> HistorySession {
        HistorySession(
            mode: mode,
            transport: transport,
            teardown: teardownClosure
        )
    }

    func teardown() async {
        await teardownClosure()
    }
}

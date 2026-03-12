import Foundation

final class ClientToolExecutionDispatchHost: @unchecked Sendable {
    private let lock = NSLock()
    private var requestHandler: (@Sendable (ToolExecuteRequestEvent, any TransportConnection) async -> Void)?

    func setRequestHandler(
        _ handler: @escaping @Sendable (ToolExecuteRequestEvent, any TransportConnection) async -> Void
    ) {
        lock.withLock {
            requestHandler = handler
        }
    }

    func handle(
        _ request: ToolExecuteRequestEvent,
        transport: any TransportConnection
    ) async {
        let handler = lock.withLock { requestHandler }
        guard let handler else { return }
        await handler(request, transport)
    }
}

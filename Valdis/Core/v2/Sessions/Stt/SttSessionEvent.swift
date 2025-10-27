import Foundation

struct SttModelSupportResponseEvent: Equatable, Sendable {
    var requestID: UUID
    var support: STTModelSupport

    init(requestID: UUID, support: STTModelSupport) {
        self.requestID = requestID
        self.support = support
    }
}

enum SttSessionEvent: Equatable, Sendable {
    case connected
    case disconnected(ServerBackedSessionDisconnection)
    case error(ServerBackedErrorEvent)
    case modelSupportResponse(SttModelSupportResponseEvent)
}

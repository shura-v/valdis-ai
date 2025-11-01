import Foundation

struct TransportCommand: Equatable, Sendable {
    enum Payload: Equatable, Sendable {
        case realtime(RealtimeEventEnvelope)
        case rest(RestCommand)
    }

    var id: UUID
    var payload: Payload

    init(id: UUID, payload: Payload) {
        self.id = id
        self.payload = payload
    }
}

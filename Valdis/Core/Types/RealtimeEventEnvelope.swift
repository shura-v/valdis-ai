import Foundation

struct RealtimeEventEnvelope: Equatable, Sendable {
    let type: RealtimeEventType
    private let payloadData: Data

    init<Event: RealtimeEvent>(_ event: Event) throws {
        self.type = Swift.type(of: event).eventType
        self.payloadData = try event.toJSON()
    }

    init(type: RealtimeEventType, payloadData: Data) {
        self.type = type
        self.payloadData = payloadData
    }

    func decode<Event: RealtimeEvent>(_ eventType: Event.Type) -> Event? {
        guard type == Event.eventType else { return nil }
        return try? Event.fromJSON(payloadData)
    }

    var payload: Data { payloadData }
}

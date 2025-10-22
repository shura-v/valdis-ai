import Foundation

struct AnyRealtimeEvent: Equatable, Sendable {
    private let box: any _AnyRealtimeEventBox

    init<Event: RealtimeEvent>(_ event: Event) {
        self.box = RealtimeEventBox(event)
    }

    var eventType: RealtimeEventType {
        box.eventType
    }

    func cast<Event: RealtimeEvent>(to type: Event.Type) -> Event? {
        box.cast(to: type)
    }
}

private protocol _AnyRealtimeEventBox: Sendable {
    var eventType: RealtimeEventType { get }
    func isEqual(to other: any _AnyRealtimeEventBox) -> Bool
    func cast<Event: RealtimeEvent>(to type: Event.Type) -> Event?
}

private struct RealtimeEventBox<Event: RealtimeEvent>: _AnyRealtimeEventBox {
    let event: Event

    init(_ event: Event) {
        self.event = event
    }

    var eventType: RealtimeEventType {
        type(of: event).eventType
    }

    func isEqual(to other: any _AnyRealtimeEventBox) -> Bool {
        guard let other = other as? RealtimeEventBox<Event> else { return false }
        return other.event == event
    }

    func cast<OtherEvent: RealtimeEvent>(to type: OtherEvent.Type) -> OtherEvent? {
        event as? OtherEvent
    }
}

extension AnyRealtimeEvent {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.box.isEqual(to: rhs.box)
    }
}

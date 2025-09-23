//
//  RealtimeEventType.swift
//  Valdis
//
//  Created by super on 23.09.2025.
//
import Foundation

enum RealtimeEventType: String, Codable {
    // inbound (client → server)
    case responseCreate = "response.create"
    case responseCancel = "response.cancel"
    case sessionUpdate = "session.update"
    
    // outbound (server → client)
    case responseCreated = "response.created"
    case responseOutputTextDelta = "response.output_text.delta"
    case responseCompleted = "response.completed"
    case responseError = "response.error"
}


protocol RealtimeEvent: Codable {
    static var eventType: RealtimeEventType { get }
    static func fromJSON(_ data: Data) throws -> Self
    func toJSON() throws -> Data
}

extension RealtimeEvent {
    static func fromJSON(_ data: Data) throws -> Self {
        return try JSONDecoder().decode(Self.self, from: data)
    }

    func toJSON() throws -> Data {
        return try JSONEncoder().encode(self)
    }
}

// MARK: - Inbound Events (client → server)

struct ResponseCreateEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseCreate

    let thread_id: String?
    let message: ChatMessage

    enum CodingKeys: String, CodingKey {
        case thread_id, message
    }
}

struct ResponseCancelEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseCancel

    let run_id: String

    enum CodingKeys: String, CodingKey {
        case run_id
    }
}

struct SessionUpdateEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.sessionUpdate

    let metadata: [String: String]?

    enum CodingKeys: String, CodingKey {
        case metadata
    }
}

// MARK: - Outbound Events (server → client)

struct ResponseCreatedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseCreated

    let thread_id: String
    let run_id: String

    enum CodingKeys: String, CodingKey {
        case thread_id, run_id
    }
}

struct OutputTextDeltaEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseOutputTextDelta

    let run_id: String
    let text: String

    enum CodingKeys: String, CodingKey {
        case run_id, text
    }
}

struct ResponseCompletedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseCompleted

    let run_id: String

    enum CodingKeys: String, CodingKey {
        case run_id
    }
}

struct ResponseErrorEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseError

    let run_id: String?
    let code: Int
    let message: String

    enum CodingKeys: String, CodingKey {
        case run_id, code, message
    }
}
